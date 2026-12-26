#!/usr/bin/env python3
"""Bundle Gate G2a RTL + DRAM model + SVA + UVM TB into single EDA Playground files.

Outputs (under build/g2a_uvm/, gitignored):
  - design.sv    (defs + all v1.0 RTL modules, single `include` stripped cleanly)
  - testbench.sv (dram model + dfi sva + g2a_uvm_tb, ready for Siemens Questa 2025.2 UVM 1.2)
"""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "build" / "g2a_uvm"
OUT.mkdir(parents=True, exist_ok=True)

DEFS_HDR = ROOT / "rtl" / "lpddr4_mc_defs.vh"
RTL_FILES = [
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
    "dv/uvm/g2a_uvm_tb.sv",
]

STRIP_INC = re.compile(r'^\s*`include\s+"lpddr4_mc_defs\.vh"\s*$', re.MULTILINE)


def read_clean(rel: str) -> str:
    txt = (ROOT / rel).read_text(encoding="utf-8")
    return f"// === {rel} ===\n" + STRIP_INC.sub("", txt) + "\n"


def main() -> None:
    import hashlib
    defs_txt = "// === rtl/lpddr4_mc_defs.vh ===\n" + DEFS_HDR.read_text(encoding="utf-8") + "\n"
    design = defs_txt + "\n".join(read_clean(p) for p in RTL_FILES)
    tb = defs_txt + "\n".join(read_clean(p) for p in TB_FILES)
    (OUT / "design.sv").write_text(design, encoding="utf-8")
    (OUT / "testbench.sv").write_text(tb, encoding="utf-8")
    h_des = hashlib.sha256(design.encode("utf-8")).hexdigest()
    h_tb = hashlib.sha256(tb.encode("utf-8")).hexdigest()
    (OUT / "sha256.txt").write_text(f"{h_des}  design.sv\n{h_tb}  testbench.sv\n", encoding="utf-8")
    print(f"Wrote {OUT / 'design.sv'} ({len(design)} bytes, sha256={h_des[:16]}...)")
    print(f"Wrote {OUT / 'testbench.sv'} ({len(tb)} bytes, sha256={h_tb[:16]}...)")


if __name__ == "__main__":
    main()
