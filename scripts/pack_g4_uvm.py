#!/usr/bin/env python3
"""Bundle Gate G4 v2.0 RTL + DRAM model + SVA + UVM TB into EDA Playground files.

Splits cleanly at module boundaries so every file is < 100,000 characters
(EDA Playground per-file limit):
  - dut_part1.sv, dut_part2.sv  (included by design.sv)
  - tb_part1.sv, tb_part2.sv    (included by testbench.sv)
Also emits combined design.sv / testbench.sv for local reference, with strict LF
bytes and SHA-256 manifest in sha256.txt.
"""
from __future__ import annotations

import hashlib
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "g4_uvm"
OUT.mkdir(parents=True, exist_ok=True)

DEFS_HDR = ROOT / "rtl" / "lpddr4_mc_defs.vh"
DUT_PART1 = [
    "rtl/lpddr4_addr_mapper.v",
    "rtl/lpddr4_apb_csr.v",
    "rtl/lpddr4_axi_v1_if.v",
    "rtl/lpddr4_data_pool.v",
    "rtl/lpddr4_bank_queue.v",
]
DUT_PART2 = [
    "rtl/lpddr4_timing_guard.v",
    "rtl/lpddr4_refresh_ctrl.v",
    "rtl/lpddr4_scheduler.v",
    "rtl/lpddr4_dfi_v1_if.v",
]
TB_PART1 = [
    "rtl/lpddr4_mc_top.v",
    "models/lpddr4_dram_model.v",
    "dv/sva/lpddr4_dfi_sva.sv",
]
TB_PART2 = [
    "dv/uvm/g4_uvm_tb.sv",
]

STRIP_INC = re.compile(r'^\s*`include\s+"lpddr4_mc_defs\.vh"\s*$', re.MULTILINE)


def read_clean(rel: str) -> str:
    txt = (ROOT / rel).read_text(encoding="utf-8").replace("\r\n", "\n")
    return f"// === {rel} ===\n" + STRIP_INC.sub("", txt) + "\n"


def write_and_hash(name: str, content: str) -> tuple[str, int]:
    p = OUT / name
    b = content.encode("utf-8")
    p.write_bytes(b)
    return hashlib.sha256(b).hexdigest(), len(b)


def main() -> None:
    defs_raw = DEFS_HDR.read_text(encoding="utf-8").replace("\r\n", "\n")
    defs_txt = "// === rtl/lpddr4_mc_defs.vh ===\n" + defs_raw + "\n"

    dut1 = defs_txt + "\n".join(read_clean(p) for p in DUT_PART1)
    dut2 = "\n".join(read_clean(p) for p in DUT_PART2)
    tb1 = defs_txt + "\n".join(read_clean(p) for p in TB_PART1)
    tb2 = "\n".join(read_clean(p) for p in TB_PART2)

    design = dut1 + "\n" + dut2
    tb = tb1 + "\n" + tb2

    manifest = []
    for name, txt in [
        ("design.sv", design),
        ("testbench.sv", tb),
        ("dut_part1.sv", dut1),
        ("dut_part2.sv", dut2),
        ("tb_part1.sv", tb1),
        ("tb_part2.sv", tb2),
    ]:
        h, n = write_and_hash(name, txt)
        manifest.append(f"{h}  {name}")
        print(f"Wrote {OUT / name} ({n} bytes, sha256={h})")
        if name.endswith(("part1.sv", "part2.sv")) and n >= 100000:
            raise SystemExit(f"ERROR: {name} is {n} bytes (>= 100000 EDA Playground limit)!")

    (OUT / "sha256.txt").write_text("\n".join(manifest) + "\n", encoding="utf-8", newline="\n")
    print('EDA Playground design.sv:     `include "dut_part1.sv" + `include "dut_part2.sv"')
    print('EDA Playground testbench.sv:  `include "tb_part1.sv" + `include "tb_part2.sv"')


if __name__ == "__main__":
    main()
