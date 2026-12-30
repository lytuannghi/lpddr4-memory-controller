#!/usr/bin/env python3
"""Bundle Gate G4 v2.0 RTL + DRAM model + SVA + UVM TB into 2 compact files (< 100 KB each)
for single-pair EDA Playground QuestaSim 2025.2 verification.

Strips comments and redundant horizontal whitespace while preserving all SystemVerilog tokens,
macros, string literals, and preprocessor directive newlines, and asserts 100% token-stream
equivalence with the uncompacted sources.
"""
from __future__ import annotations

import hashlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "g4_uvm_compact"
OUT.mkdir(parents=True, exist_ok=True)

DEFS_HDR = ROOT / "rtl" / "lpddr4_mc_defs.vh"
DUT_FILES = [
    "rtl/lpddr4_addr_mapper.v",
    "rtl/lpddr4_apb_csr.v",
    "rtl/lpddr4_axi_v1_if.v",
    "rtl/lpddr4_data_pool.v",
    "rtl/lpddr4_bank_queue.v",
    "rtl/lpddr4_timing_guard.v",
    "rtl/lpddr4_refresh_ctrl.v",
    "rtl/lpddr4_scheduler.v",
    "rtl/lpddr4_dfi_v1_if.v",
]
TB_FILES = [
    "rtl/lpddr4_mc_top.v",
    "models/lpddr4_dram_model.v",
    "dv/sva/lpddr4_dfi_sva.sv",
    "dv/uvm/g4_uvm_tb.sv",
]
STRIP_INC = re.compile(r'^\s*`include\s+"lpddr4_mc_defs\.vh"\s*$', re.MULTILINE)


def compact_sv(src: str) -> str:
    """Strip comments and redundant whitespace while preserving strings, tokens, and newlines."""
    out: list[str] = []
    i = 0
    n = len(src)
    while i < n:
        c = src[i]
        if c == '"':
            j = i + 1
            while j < n:
                if src[j] == "\\" and j + 1 < n:
                    j += 2
                    continue
                if src[j] == '"':
                    j += 1
                    break
                j += 1
            out.append(src[i:j])
            i = j
        elif c == "/" and i + 1 < n and src[i + 1] == "/":
            j = src.find("\n", i)
            if j == -1:
                break
            i = j
        elif c == "/" and i + 1 < n and src[i + 1] == "*":
            j = src.find("*/", i + 2)
            if j == -1:
                break
            out.append(" ")
            i = j + 2
        else:
            out.append(c)
            i += 1
    lines: list[str] = []
    for line in "".join(out).splitlines():
        s = line.strip()
        if not s:
            continue
        if '"' not in s:
            s = re.sub(r"[ \t]+", " ", s)
        lines.append(s)
    return "\n".join(lines) + "\n"


def sv_tokens(src: str) -> list[str]:
    """Tokenize SV source directly (ignoring comments outside strings) without calling compact_sv."""
    toks: list[str] = []
    rx = re.compile(
        r'"(?:\\.|[^"\\])*"'
        r'|//[^\n]*'
        r'|/\*[\s\S]*?\*/'
        r"|`?[A-Za-z_][A-Za-z0-9_$]*"
        r"|\d+\'[bdhoBDHO][0-9a-fA-FxXzZ_]+"
        r'|\d+'
        r'|===|!==|<=|>=|<<|>>|&&|\|\||\+:|-:'
        r'|[^\s]'
    )
    for m in rx.finditer(src):
        t = m.group(0)
        if t.startswith("//") or t.startswith("/*"):
            continue
        toks.append(t)
    return toks


def build_bundle(files: list[str]) -> str:
    parts = [DEFS_HDR.read_text(encoding="utf-8").replace("\r\n", "\n")]
    for rel in files:
        txt = (ROOT / rel).read_text(encoding="utf-8").replace("\r\n", "\n")
        parts.append(STRIP_INC.sub("", txt))
    raw = "\n".join(parts)
    comp = compact_sv(raw)
    assert sv_tokens(raw) == sv_tokens(comp), "TOKEN STREAM MISMATCH!"
    return comp


def main() -> None:
    manifest: list[str] = []
    for name, files in [("design.sv", DUT_FILES), ("testbench.sv", TB_FILES)]:
        txt = build_bundle(files)
        b = txt.encode("utf-8")
        assert len(b) < 100000, f"{name} exceeds 100k limit: {len(b)}"
        (OUT / name).write_bytes(b)
        h = hashlib.sha256(b).hexdigest()
        manifest.append(f"{h}  {name}  ({len(b)} bytes)")
        print(f"{name}: {len(b)} bytes, sha256={h}")
    (OUT / "sha256.txt").write_text("\n".join(manifest) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
