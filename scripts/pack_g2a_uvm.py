#!/usr/bin/env python3
"""Bundle Gate G2a RTL + DRAM model + SVA + UVM TB into single EDA Playground files.

Outputs (under build/g2a_uvm/, gitignored):
  - design.sv    (defs + all v1.0 RTL modules, single `include` stripped cleanly)
  - testbench.sv (mc_top + dram model + dfi sva + g2a_uvm_tb, ready for Questa 2025.2 UVM 1.2)
Writes strict LF bytes and hashes actual on-disk bytes (G2a-F4).
"""
from __future__ import annotations

import hashlib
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
    txt = (ROOT / rel).read_text(encoding="utf-8").replace("\r\n", "\n")
    return f"// === {rel} ===\n" + STRIP_INC.sub("", txt) + "\n"


def main() -> None:
    defs_raw = DEFS_HDR.read_text(encoding="utf-8").replace("\r\n", "\n")
    defs_txt = "// === rtl/lpddr4_mc_defs.vh ===\n" + defs_raw + "\n"
    design = defs_txt + "\n".join(read_clean(p) for p in RTL_FILES)
    tb = defs_txt + "\n".join(read_clean(p) for p in TB_FILES)
    des_path = OUT / "design.sv"
    tb_path = OUT / "testbench.sv"
    des_path.write_bytes(design.encode("utf-8"))
    tb_path.write_bytes(tb.encode("utf-8"))
    # Hash ACTUAL on-disk bytes!
    des_bytes = des_path.read_bytes()
    tb_bytes = tb_path.read_bytes()
    h_des = hashlib.sha256(des_bytes).hexdigest()
    h_tb = hashlib.sha256(tb_bytes).hexdigest()
    (OUT / "sha256.txt").write_text(
        f"{h_des}  design.sv\n{h_tb}  testbench.sv\n", encoding="utf-8", newline="\n"
    )
    print(f"Wrote {des_path} ({len(des_bytes)} bytes, sha256={h_des})")
    print(f"Wrote {tb_path} ({len(tb_bytes)} bytes, sha256={h_tb})")


if __name__ == "__main__":
    main()
