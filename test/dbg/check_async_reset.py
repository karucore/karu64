#!/usr/bin/env python3
"""Scan rule for the conventional debug top, karudbg_top: every asynchronous
reset pin belongs to a TCK register and is driven by the trst_n port itself,
through no gate and no register.

Two checks:

  1. Census, on the sources as written (every `ifdef branch counts): the
     files of dbg/karudbg.f and the headers beside them. An always block with
     more than one edge in its sensitivity list is an asynchronous set or
     reset. Such blocks may exist only in the three transport files, and each
     must be clocked by tck and reset by "negedge trst_n".

  2. Connectivity. Yosys elaborates karudbg_top with the transport files and
     leaves karudbg_core unresolved (it has no asynchronous block, by check
     1), then runs proc and flatten. In that netlist every cell with an
     asynchronous control has the bit of the trst_n port on that control and
     the bit of the tck port on its clock, and there is no latch.

--self-test also runs mutants, each of which one of the checks must reject.

SPDX-License-Identifier: BSD-3-Clause
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
TOP = "karudbg_top"
TRANSPORT = ["dbg/karudbg_jtag.v", "dbg/karudbg_jtag_tap.v", "dbg/karudbg_cdc.v"]
ELABORATED = ["dbg/karudbg_top.v"] + TRANSPORT
ASYNC_PORTS = ("ARST", "SET", "CLR", "ALOAD")
ALWAYS = re.compile(r"\balways\s*@\s*\(([^)]*)\)")
EDGE = re.compile(r"\b(posedge|negedge)\s+([A-Za-z_]\w*)")

# name, file, old text, new text, the check that must reject it
MUTANTS = [
    ("rst-gates-dtm-reset", "dbg/karudbg_jtag.v",
     ".tdi(tdi), .trst_n(trst_n),", ".tdi(tdi), .trst_n(trst_n && !rst),", "connectivity"),
    ("rst-gates-crossing-reset", "dbg/karudbg_cdc.v",
     "    always @(posedge tck or negedge trst_n) begin\n        if (!trst_n) begin\n            resp_sync1",
     "    wire reset_n;\n    assign reset_n = trst_n && !rst;\n"
     "    always @(posedge tck or negedge reset_n) begin\n        if (!reset_n) begin\n            resp_sync1",
     "census"),
    ("register-drives-reset", "dbg/karudbg_top.v",
     ".tdi(tdi),.trst_n(trst_n),.tdo(tdo)",
     ".tdi(tdi),.trst_n(release_q),.tdo(tdo)", "connectivity"),
    ("asynchronous-reset-in-dm", "dbg/karudbg.v",
     "always @(posedge clk)", "always @(posedge clk or posedge rst)", "census"),
]
# The register of the third mutant: a release stage in front of the reset.
RELEASE_STAGE = ("    reg release_q;\n"
                 "    always @(posedge tck or negedge trst_n)\n"
                 "        if (!trst_n) release_q <= 1'b0; else release_q <= 1'b1;\n")


def manifest():
    return [x for line in (ROOT / "dbg/karudbg.f").read_text().splitlines()
            if (x := line.split("//", 1)[0].strip())]


def census(texts):
    """texts: {relative path: source}. Returns (blocks, violations)."""
    blocks, bad = [], []
    for path in sorted(texts):
        text = re.sub(r"//[^\n]*", "", texts[path])
        for found in ALWAYS.finditer(text):
            edges = EDGE.findall(found.group(1))
            if len(edges) < 2:
                continue
            line = text.count("\n", 0, found.start()) + 1
            blocks.append((path, line, edges))
            if path not in TRANSPORT:
                bad.append(f"{path}:{line}: asynchronous block outside the transport: {found.group(1).strip()}")
            elif len(edges) != 2 or edges[0][1] != "tck" or edges[1] != ("negedge", "trst_n"):
                bad.append(f"{path}:{line}: not 'tck or negedge trst_n': {found.group(1).strip()}")
    return blocks, bad


def connectivity(work, sources):
    """sources: the four files to elaborate. Returns (summary, violations)."""
    work.mkdir(parents=True, exist_ok=True)
    out = work / "netlist.json"
    script = "".join(f"read_verilog -Irtl -Idbg -DKARU_DBG {path}\n" for path in sources)
    # No -check: karudbg_core stays an unresolved cell.
    script += f"hierarchy -top {TOP}\nproc\nflatten\nwrite_json {out}\n"
    (work / "elab.ys").write_text(script)
    run = subprocess.run(["yosys", "-q", "-l", str(work / "yosys.log"), str(work / "elab.ys")],
                         cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if run.returncode:
        raise RuntimeError(f"yosys failed; see {work / 'yosys.log'}:\n" + "\n".join(run.stdout.splitlines()[-5:]))
    module = json.loads(out.read_text())["modules"][TOP]
    ports = module["ports"]
    trst, tck = ports["trst_n"]["bits"], ports["tck"]["bits"]
    bad, cells, bits, falling = [], 0, 0, 0
    for name, cell in sorted(module["cells"].items()):
        kind, conn = cell["type"], cell["connections"]
        if "latch" in kind:
            bad.append(f"{name}: latch ({kind})")
            continue
        controls = [port for port in ASYNC_PORTS if port in conn]
        if not controls:
            continue
        cells += 1
        bits += len(conn["Q"])
        falling += int(cell["parameters"].get("CLK_POLARITY", "1"), 2) == 0
        for port in controls:
            if conn[port] != trst:
                bad.append(f"{name}: {port} of {kind} is not the trst_n port")
        if conn["CLK"] != tck:
            bad.append(f"{name}: clock of {kind} is not the tck port")
    if not cells:
        bad.append("no cell with an asynchronous control: the check sees nothing")
    return dict(cells=cells, bits=bits, falling_edge_cells=falling), bad


def check(work, overrides=None):
    """overrides: {relative path: replacement text}. Returns {check: violations}, summary."""
    overrides = overrides or {}
    names = manifest() + sorted(str(p.relative_to(ROOT)) for d in ("rtl", "dbg") for p in (ROOT / d).glob("*.vh"))
    texts = {name: overrides.get(name, (ROOT / name).read_text()) for name in names}
    blocks, census_bad = census(texts)
    sources = []
    for name in ELABORATED:
        if name in overrides:
            copy = work / Path(name).name
            work.mkdir(parents=True, exist_ok=True)
            copy.write_text(overrides[name])
            sources.append(str(copy))
        else:
            sources.append(name)
    summary, conn_bad = connectivity(work, sources)
    summary["blocks"] = len(blocks)
    return {"census": census_bad, "connectivity": conn_bad}, summary


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", default="_build/dbg/async-reset")
    parser.add_argument("--self-test", action="store_true", help="also run the mutants")
    args = parser.parse_args()
    out = (ROOT / args.out).resolve()
    found, summary = check(out / "design")
    for kind in found:
        for line in found[kind]:
            print(f"FAIL {kind}: {line}")
    if any(found.values()):
        sys.exit(1)
    print(f"PASS asynchronous resets of {TOP}: {summary['blocks']} blocks, all in the transport; "
          f"{summary['cells']} cells, {summary['bits']} register bits "
          f"({summary['falling_edge_cells']} cells on the falling edge of tck), "
          f"each reset by the trst_n port and clocked by the tck port; no latch")
    if args.self_test:
        for name, path, old, new, expected in MUTANTS:
            text = (ROOT / path).read_text()
            if text.count(old) < 1:
                sys.exit(f"mutant {name}: text not found in {path}")
            text = text.replace(old, new, 1)
            if name == "register-drives-reset":
                marker = "    karudbg_jtag #(.IDCODE(IDCODE)) dtm ("
                if text.count(marker) != 1:
                    sys.exit(f"mutant {name}: instance not found in {path}")
                text = text.replace(marker, RELEASE_STAGE + marker)
            rejected, _ = check(out / f"mutant-{name}", {path: text})
            if not rejected[expected]:
                sys.exit(f"FAIL mutant {name}: accepted by the {expected} check")
            print(f"PASS mutant {name}: {expected}: {rejected[expected][0]}")
        print(f"PASS asynchronous-reset check: {len(MUTANTS)} of {len(MUTANTS)} mutants rejected")
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")


if __name__ == "__main__":
    main()
