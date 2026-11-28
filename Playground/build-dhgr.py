#!/usr/bin/env python3
"""Assemble the Merlin source for the DHGR Applesoft extensions."""

import argparse
from pathlib import Path
import re
from runpy import run_path


DIRECTORY = Path(__file__).resolve().parent
SOURCE = DIRECTORY / "dhgr.s"
SYMBOL = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def term(text, symbols):
    text = text.strip()
    if text.startswith("$"):
        return int(text[1:], 16)
    if text.startswith("%"):
        return int(text[1:], 2)
    if text.isdecimal():
        return int(text)
    if SYMBOL.fullmatch(text):
        return symbols[text]
    raise ValueError(f"invalid expression term {text!r}")


def evaluate(expression, symbols):
    first, *rest = re.split(r"([+-])", expression.strip())
    value = 0 if not first and rest else term(first, symbols)
    for operator, operand in zip(rest[::2], rest[1::2]):
        number = term(operand, symbols)
        value = value + number if operator == "+" else value - number
    return value


def byte_value(expression, symbols):
    expression = expression.strip()
    if expression.startswith("#"):
        expression = expression[1:]
    high_byte = expression.startswith(">")
    if expression.startswith(("<", ">")):
        expression = expression[1:]
    value = evaluate(expression, symbols)
    return (value >> 8 if high_byte else value) & 0xFF


def addressing_mode(opcode, operand, opcodes, symbols):
    if not operand:
        return ("acc" if (opcode, "acc") in opcodes else "imp"), operand
    if (opcode, "rel") in opcodes:
        return "rel", operand
    if operand.startswith("#"):
        return "imm", operand[1:]

    for pattern, mode in ((r"\((.+),X\)", "izx"), (r"\((.+)\),Y", "izy"),
                          (r"\((.+)\)", "ind")):
        match = re.fullmatch(pattern, operand, re.IGNORECASE)
        if match:
            return mode, match[1]

    small, large = "zp", "abs"
    index = operand[-2:].upper()
    if index in (",X", ",Y"):
        suffix = index[1].lower()
        small, large = "zp" + suffix, "ab" + suffix
        operand = operand[:-2]
    if (opcode, small) not in opcodes:
        return large, operand
    if (opcode, large) not in opcodes:
        return small, operand
    try:
        value = evaluate(operand, symbols)
    except KeyError:
        # Reserve an absolute operand for a forward reference in pass one.
        return large, operand
    return (small if 0 <= value < 0x100 else large), operand


def assemble(path):
    """Assemble one contiguous 6502 binary using ORG, EQU, and DFB."""
    cpu = run_path(str(DIRECTORY.parent / "Data" / "dis6502.py"))
    opcodes = {instruction: opcode for opcode, instruction in cpu["OPS"].items()}
    widths = cpu["_modes"]
    lines = path.read_text(encoding="ascii").splitlines()
    origin = address = None
    symbols = {}
    statements = []
    number = 0
    try:
        for number, line in enumerate(lines, 1):
            line = line.split(";", 1)[0].rstrip()
            if not line or line.lstrip().startswith("*"):
                continue
            label = None
            if not line[0].isspace():
                parts = line.split(maxsplit=1)
                label = parts[0]
                line = parts[1] if len(parts) == 2 else ""
                if not SYMBOL.fullmatch(label):
                    raise ValueError(f"invalid label {label!r}")
                if label in symbols:
                    raise ValueError(f"duplicate label {label}")
            fields = line.split(maxsplit=1)
            opcode = fields[0].upper() if fields else ""
            operand = fields[1] if len(fields) == 2 else ""

            if opcode == "EQU":
                if label is None:
                    raise ValueError("EQU requires a label")
                symbols[label] = evaluate(operand, symbols)
                continue
            if opcode == "ORG":
                if origin is not None:
                    raise ValueError("expected one ORG at the start of the program")
                origin = address = evaluate(operand, symbols)
                if not 0 <= origin < 0x10000:
                    raise ValueError("ORG is outside the 6502 address space")
            if address is None:
                raise ValueError("expected ORG before code or data")
            if label is not None:
                symbols[label] = address
            if opcode in ("", "ORG"):
                continue
            if opcode == "DFB":
                size = len(operand.split(","))
                mode, code = "data", None
            else:
                mode, operand = addressing_mode(opcode, operand, opcodes, symbols)
                code = opcodes.get((opcode, mode))
                if code is None:
                    raise ValueError(f"unsupported instruction or addressing mode for {opcode}")
                size = widths[mode]
            statements.append((number, address, code, mode, operand))
            address += size
            if address > 0x10000:
                raise ValueError("code or data exceeds the 6502 address space")

        if not statements:
            raise ValueError("no code or data to assemble")
        binary = bytearray()
        for number, address, code, mode, operand in statements:
            if mode == "data":
                binary.extend(byte_value(item, symbols) for item in operand.split(","))
                continue
            binary.append(code)
            size = widths[mode] - 1
            if not size:
                continue
            if mode == "imm":
                binary.append(byte_value(operand, symbols))
                continue
            value = evaluate(operand, symbols)
            if mode == "rel":
                value -= address + 2
                if not -128 <= value <= 127:
                    raise ValueError("branch target is out of range")
                value &= 0xFF
            if not 0 <= value < (1 << (size * 8)):
                raise ValueError(f"address out of range for {mode} addressing")
            binary.extend(value.to_bytes(size, "little"))
    except KeyError as error:
        raise ValueError(f"{path}:{number}: undefined symbol {error.args[0]}") from error
    except ValueError as error:
        raise ValueError(f"{path}:{number}: {error}") from error
    return origin, bytes(binary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "-o", "--output", type=Path,
        help="output file (default: DHGR#0661C0.bin next to this script)",
    )
    args = parser.parse_args()
    try:
        origin, binary = assemble(SOURCE)
        output = args.output or DIRECTORY / f"DHGR#06{origin:04X}.bin"
        output.write_bytes(binary)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    print(f"Wrote {output} ({len(binary)} bytes, load at ${origin:04X})")


if __name__ == "__main__":
    main()
