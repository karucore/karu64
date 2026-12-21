#!/usr/bin/env python3
"""The island ROM as a Verilog module with its contents, for an ASIC build.

    flow/asic/island_rom.py ROM.hex -o karudbg_island_rom.v [--words 8192]
    flow/asic/island_rom.py ROM.hex --check karudbg_island_rom.v

Synthesis for an ASIC ignores the initial block that loads the ROM model of
dbg/karudbg_island.v, so with KARU_ASIC the island takes its ROM from the
module karudbg_island_rom in another source file. This script writes that
file from the ROM image: plain Verilog-2001, the contents as the items of
one case statement, a word that is not listed reads as zero. Add the file to
the source list and define KARU_DBG_ISLAND_ROM_EXTERNAL.

The image is a $readmemh file of 64-bit words, the first at the ROM's base
address (what the ROM build's hexdump step writes). The module holds the
window code and whatever key that code carries, so the file is written with
mode 0600 whatever it was before: keep it where the image is kept. A ROM
macro takes the image itself, behind a module of the same name and ports
that the integration writes.

--words is the ROM's size in 64-bit words, (AUTH_ROM_END - AUTH_ROM_BASE)/8,
8192 by default, a power of two. --check reads a module file back and
compares it with the image.
"""

import argparse
import hashlib
import os
import re
import sys

FORMAT = "karudbg-island-rom-2"


class Refuse(Exception):
    pass


def read_image(path, words):
    """The words of a $readmemh file: {index: value}, zero words left out."""
    try:
        raw = open(path, "rb").read()
    except OSError as e:
        raise Refuse(f"cannot read {path}: {e.strerror}")
    try:
        text = raw.decode("ascii")
    except UnicodeDecodeError:
        raise Refuse(f"{path} is not a text file: the image must be a $readmemh file, not the binary")
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    text = re.sub(r"//[^\n]*", " ", text)
    image, at, seen = {}, 0, 0
    for token in text.split():
        if token.startswith("@"):
            if not re.fullmatch(r"@[0-9a-fA-F]+", token):
                raise Refuse(f"{path}: bad address {token!r}")
            at = int(token[1:], 16)
            continue
        digits = token.replace("_", "")
        if not re.fullmatch(r"[0-9a-fA-F]+", digits):
            raise Refuse(f"{path}: {token!r} is not a hex word (x and z are not contents)")
        value = int(digits, 16)
        if value >> 64:
            raise Refuse(f"{path}: {token!r} is longer than 64 bits")
        if at >= words:
            raise Refuse(f"{path}: word {at} is outside a ROM of {words} words")
        if at in image:
            raise Refuse(f"{path}: word {at} is given twice")
        image[at] = value
        at += 1
        seen += 1
    if not seen:
        raise Refuse(f"{path} holds no words")
    nonzero = {k: v for k, v in image.items() if v}
    if not nonzero:
        raise Refuse(f"{path}: every word is zero, which is no ROM")
    return nonzero, seen, hashlib.sha256(raw).hexdigest()


def address_bits(words):
    if words < 2 or words & (words - 1):
        raise Refuse(f"--words {words}: the ROM's size must be a power of two, 2 or more")
    return words.bit_length() - 1


def module(image, words, digest, given):
    aw = address_bits(words)
    digits = (aw + 3) // 4
    lines = [
        f"// {FORMAT} words={words} given={given} nonzero={len(image)} image-sha256={digest}",
        "// The island ROM with its contents, for dbg/karudbg_island.v built with",
        "// KARU_DBG_ISLAND_ROM_EXTERNAL. Written by flow/asic/island_rom.py from the",
        "// ROM image: do not edit, write it again. One port, 64-bit words, addr_i in",
        "// words from the ROM's base; a cycle with en_i high is a read, and the word",
        "// is on rdata_o from the next clock edge until the next read. A word that",
        "// is not listed is zero. No initial block and no reset.",
        "module karudbg_island_rom #(",
        f"    parameter integer AW = {aw}",
        ") (",
        "    input wire clk,",
        "    input wire en_i,",
        "    input wire [AW-1:0] addr_i,",
        "    output reg [63:0] rdata_o",
        ");",
        "    always @(posedge clk) begin",
        "        if (en_i) begin",
        "            case (addr_i)",
    ]
    for index in sorted(image):
        lines.append(f"                {aw}'h{index:0{digits}x}: rdata_o <= 64'h{image[index]:016x};")
    lines += [
        "                default: rdata_o <= 64'h0000000000000000;",
        "            endcase",
        "        end",
        "    end",
        "endmodule",
    ]
    return "\n".join(lines) + "\n"


def read_module(path):
    """What a module file says: (words, {index: value}). Every line of it is
    one that module() writes, so nothing else can hide in the file."""
    try:
        lines = open(path).read().splitlines()
    except OSError as e:
        raise Refuse(f"cannot read {path}: {e.strerror}")
    first = re.fullmatch(rf"// {FORMAT} words=(\d+) given=(\d+) nonzero=(\d+) image-sha256=([0-9a-f]{{64}})",
                         lines[0] if lines else "")
    if not first:
        raise Refuse(f"{path} is not a module file of this script")
    words, given, count, digest = int(first.group(1)), int(first.group(2)), int(first.group(3)), first.group(4)
    aw = address_bits(words)
    image = {}
    for line in lines:
        item = re.fullmatch(rf"\s*{aw}'h([0-9a-f]+): rdata_o <= 64'h([0-9a-f]{{16}});", line)
        if not item:
            continue
        index = int(item.group(1), 16)
        if index >= words or index in image:
            raise Refuse(f"{path}: word {index} is outside the ROM or given twice")
        image[index] = int(item.group(2), 16)
    if len(image) != count:
        raise Refuse(f"{path}: {len(image)} case items, the first line says {count}")
    if "\n".join(lines) + "\n" != module(image, words, digest, given):
        raise Refuse(f"{path} is not as this script writes it")
    return words, image


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("image", help="the ROM image, a $readmemh file of 64-bit words")
    ap.add_argument("-o", "--out", help="the module file to write")
    ap.add_argument("--words", type=int, default=8192, help="ROM size in 64-bit words (8192)")
    ap.add_argument("--check", metavar="FILE", help="compare a module file with the image instead")
    args = ap.parse_args()
    try:
        if bool(args.out) == bool(args.check):
            raise Refuse("give one of -o and --check")
        image, given, digest = read_image(args.image, args.words)
        if args.check:
            words, held = read_module(args.check)
            if words != args.words:
                raise Refuse(f"{args.check} is for a ROM of {words} words, not {args.words}")
            if held != image:
                wrong = sorted(k for k in set(held) | set(image) if held.get(k, 0) != image.get(k, 0))
                raise Refuse(f"{args.check} differs from {args.image} in {len(wrong)} words, the first at {wrong[0]}")
            print(f"island ROM module: {args.check} holds {args.image} ({len(image)} words that are not zero)")
            return 0
        # The contents may be a key: readable by the owner only, and an
        # existing file is narrowed before anything is written to it.
        text = module(image, args.words, digest, given)
        try:
            fd = os.open(args.out, os.O_WRONLY | os.O_CREAT, 0o600)
            with os.fdopen(fd, "w") as f:
                os.fchmod(fd, 0o600)
                f.truncate(0)
                f.write(text)
        except OSError as e:
            raise Refuse(f"cannot write {args.out}: {e.strerror}")
        print(f"island ROM module: {args.out}, {len(image)} of {given} words not zero, "
              f"ROM of {args.words} words, image sha256 {digest[:16]}")
        return 0
    except Refuse as e:
        print(f"island_rom.py: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
