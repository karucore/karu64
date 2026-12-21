#!/usr/bin/env python3
"""The switch straps of the VCU118 board top, with their soft switches.

The board top cannot be simulated here (MIG, clocking and transceiver IP),
so its straps are checked on the parsed netlist of
flow/fpga/vcu118_ddr_top.v with the debug image's KARU_DBG, KARU_DBG_AUTH
and KARU_ZKR, without resolving the instances:

  * there are four soft switches, karu_softstrap cells named
    g_strap_sw[0] to g_strap_sw[3] (the names flow/fpga/strap_variant.tcl
    looks for), each built 0 and as a look-up table (SIM = 0);
  * each switch is still read through its two registers, dip_i to dip_meta
    to dip_q;
  * what the design reads as the straps is, as a function of the eight bits
    and of nothing else:
        lifecycle  karudbg_core.lc_i[i]       = dip_q[i] OR soft[i], i = 0, 1
        hold       karudbg_core.hold_strap_i  = dip_q[2] OR soft[2]
        entropy    karu_entropy_src.en_i      = NOT (dip_q[3] OR soft[3])
    The functions are evaluated for all 256 values of the eight bits. OR is
    the point: a soft switch adds to SW12 and takes no switch back, so a
    switch that is on holds for every strap variant of the image.

--self-test also applies the mutants below to a copy of the top; each must
fail the check.
"""
# SPDX-License-Identifier: BSD-2-Clause
import argparse
import itertools
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
TOP = ROOT / "flow/fpga/vcu118_ddr_top.v"
DEFINES = ["KARU_DBG", "KARU_DBG_AUTH", "KARU_ZKR", "KARU_ETH_SGMII"]

OR = "assign\t\tsw            = dip_q | sw_soft;"
MUTANTS = [
    ("a soft switch is ANDed with its switch", OR, OR.replace("dip_q | sw_soft", "dip_q & sw_soft")),
    ("a soft switch takes its switch back", OR, OR.replace("dip_q | sw_soft", "dip_q ^ sw_soft")),
    ("SW12 is not read", OR, OR.replace("dip_q | sw_soft", "sw_soft")),
    ("the soft switches are not read", OR, OR.replace("dip_q | sw_soft", "dip_q")),
    ("the soft switches in the reverse order", OR,
     OR.replace("dip_q | sw_soft", "dip_q | {sw_soft[0], sw_soft[1], sw_soft[2], sw_soft[3]}")),
    ("a soft switch built on", ".VALUE(1'b0)) s (.o(sw_soft[gsw]));", ".VALUE(1'b1)) s (.o(sw_soft[gsw]));"),
    ("a soft switch as a plain constant", "karu_softstrap #(.SIM(0), .VALUE(1'b0)) s", "karu_softstrap #(.SIM(1), .VALUE(1'b0)) s"),
    ("the entropy strap not inverted", "wire\t\tstrap_entropy = !sw[3];", "wire\t\tstrap_entropy = sw[3];"),
    ("the hold read from position 2", "wire\t\tstrap_hold    = sw[2];", "wire\t\tstrap_hold    = sw[1];"),
    ("a switch read after one register", "dip_q    <= dip_meta;", "dip_q    <= dip_i;"),
]


class Netlist:
    def __init__(self, module):
        self.cells = module["cells"]
        self.nets = module["netnames"]
        self.ports = module["ports"]
        self.driver = {}                         # bit -> (cell name, output port, index)
        for name, cell in self.cells.items():
            # an unresolved instance has no port directions; its outputs are then not known as drivers
            for port, bits in cell["connections"].items():
                if cell.get("port_directions", {}).get(port) == "output":
                    for i, b in enumerate(bits):
                        if isinstance(b, int):
                            self.driver[b] = (name, port, i)

    def bits(self, name):
        if name not in self.nets:
            raise RuntimeError(f"no net {name}")
        return self.nets[name]["bits"]

    def value(self, bit, leaves):
        """The value of a bit for the given leaf values, through the combinational cells."""
        if bit in ("0", "1"):
            return int(bit)
        if bit in leaves:
            return leaves[bit]
        if bit not in self.driver:
            raise RuntimeError(f"a strap depends on bit {bit}, which is neither a switch register nor a soft switch")
        name, port, i = self.driver[bit]
        cell = self.cells[name]
        kind, con = cell["type"], cell["connections"]
        get = lambda p, j: self.value(con[p][j], leaves)
        width = lambda p: len(con[p])
        if kind in ("$or", "$and", "$xor", "$xnor"):
            a = get("A", i) if i < width("A") else 0
            b = get("B", i) if i < width("B") else 0
            return {"$or": a | b, "$and": a & b, "$xor": a ^ b, "$xnor": 1 - (a ^ b)}[kind]
        if kind == "$not":
            return 1 - get("A", i)
        if kind in ("$logic_not", "$reduce_or", "$reduce_bool", "$reduce_and"):
            if i:
                return 0
            vals = [get("A", j) for j in range(width("A"))]
            return {"$logic_not": int(not any(vals)), "$reduce_or": int(any(vals)), "$reduce_bool": int(any(vals)),
                    "$reduce_and": int(all(vals))}[kind]
        if kind == "$mux":
            return get("B", i) if self.value(con["S"][0], leaves) else get("A", i)
        raise RuntimeError(f"a strap goes through a {kind} cell ({name}), which this check does not evaluate")

    def register_input(self, bit):
        """The D input of the register that drives a bit, and its clock."""
        if bit not in self.driver:
            raise RuntimeError(f"bit {bit} is not driven by a register")
        name, port, i = self.driver[bit]
        cell = self.cells[name]
        if cell["type"] != "$dff" or port != "Q":
            raise RuntimeError(f"bit {bit} is driven by a {cell['type']} cell, not by a plain register")
        return cell["connections"]["D"][i], cell["connections"]["CLK"][0]


def check(source, work):
    netlist = work / "top.json"
    defines = " ".join("-D" + d for d in DEFINES)
    result = subprocess.run(
        ["yosys", "-q", "-p",
         f"read_verilog -sv {defines} -I{ROOT}/rtl -I{ROOT}/dbg -I{ROOT}/flow/fpga {source}; proc; opt_clean; write_json {netlist}"],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise RuntimeError("yosys failed:\n" + "\n".join(result.stdout.splitlines()[-5:]))
    n = Netlist(json.loads(netlist.read_text())["modules"]["vcu118_ddr_top"])
    errors = []

    # the four soft switches, by the names the conversion looks for
    straps = {name: cell for name, cell in n.cells.items() if cell["type"].split("\\")[-1] == "karu_softstrap"}
    want = [f"g_strap_sw[{i}].s" for i in range(4)]
    if sorted(straps) != want:
        return [f"the soft switches are not exactly {', '.join(want)}: found {', '.join(sorted(straps)) or 'none'}"]
    soft = []
    for name in want:
        cell = straps[name]
        par = cell.get("parameters", {})
        if int(par.get("VALUE", "1"), 2) != 0:
            errors.append(f"{name} is not built 0")
        if int(par.get("SIM", "1"), 2) != 0:
            errors.append(f"{name} is not a look-up table (SIM is not 0)")
        out = cell["connections"].get("o", [])
        if len(out) != 1 or not isinstance(out[0], int):
            errors.append(f"{name}.o is not connected to a net")
            return errors
        soft.append(out[0])

    # each switch through its two registers
    try:
        dip_q, dip_i = n.bits("dip_q"), n.ports["dip_i"]["bits"]
        for i in range(4):
            meta, clock_q = n.register_input(dip_q[i])
            pin, clock_meta = n.register_input(meta)
            if pin != dip_i[i]:
                errors.append(f"dip_q[{i}] is not dip_i[{i}] after two registers")
            if clock_q != clock_meta:
                errors.append(f"the two registers of switch {i + 1} have different clocks")
    except (RuntimeError, KeyError) as e:
        return errors + [f"the switch synchroniser: {e}"]

    cores = [c for c in n.cells.values() if c["type"].split("\\")[-1] == "karudbg_core"]
    sources = [c for c in n.cells.values() if c["type"].split("\\")[-1] == "karu_entropy_src"]
    if len(cores) != 1 or len(sources) != 1:
        return errors + ["expected exactly one karudbg_core and one karu_entropy_src instance"]
    lc, hold, en = cores[0]["connections"].get("lc_i", []), cores[0]["connections"].get("hold_strap_i", []), \
        sources[0]["connections"].get("en_i", [])
    if len(lc) != 2 or len(hold) != 1 or len(en) != 1:
        return errors + ["lc_i, hold_strap_i or en_i does not have its width"]
    readers = [("lifecycle bit 0 (karudbg_core.lc_i[0])", lc[0], lambda d, s: d[0] | s[0]),
               ("lifecycle bit 1 (karudbg_core.lc_i[1])", lc[1], lambda d, s: d[1] | s[1]),
               ("the hold (karudbg_core.hold_strap_i)", hold[0], lambda d, s: d[2] | s[2]),
               ("the entropy enable (karu_entropy_src.en_i)", en[0], lambda d, s: 1 - (d[3] | s[3]))]
    for what, bit, expect in readers:
        try:
            for values in itertools.product((0, 1), repeat=8):
                d, s = values[:4], values[4:]
                leaves = dict(zip(dip_q, d)); leaves.update(zip(soft, s))
                if n.value(bit, leaves) != expect(d, s):
                    errors.append(f"{what} is not its switch ORed with its soft switch: "
                                  f"wrong for switches {''.join(map(str, d))}, soft switches {''.join(map(str, s))} (positions 1 2 3 4)")
                    break
        except RuntimeError as e:
            errors.append(f"{what}: {e}")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True)
    parser.add_argument("--self-test", action="store_true", help="also apply the mutants")
    args = parser.parse_args()
    work = Path(args.out)
    work.mkdir(parents=True, exist_ok=True)
    errors = check(TOP, work)
    if errors:
        print("FAIL switch straps of vcu118_ddr_top: " + "; ".join(errors))
        sys.exit(1)
    print("PASS switch straps of vcu118_ddr_top: four soft switches g_strap_sw[0..3], built 0, as look-up tables; "
          "lifecycle, hold and entropy enable are each their switch, read through two registers, ORed with its soft "
          "switch, for all 256 values")
    if args.self_test:
        text = TOP.read_text()
        for name, before, after in MUTANTS:
            if text.count(before) != 1:
                raise RuntimeError(f"mutant site not found exactly once: {name}")
            copy = work / "vcu118_ddr_top_mutant.v"
            copy.write_text(text.replace(before, after))
            errors = check(copy, work)
            if not errors:
                print(f"NOT detected: {name}")
                sys.exit(1)
            print(f"detected mutant ({name}): {errors[0]}")
        print(f"PASS switch-strap check: {len(MUTANTS)} of {len(MUTANTS)} mutants rejected")


if __name__ == "__main__":
    main()
