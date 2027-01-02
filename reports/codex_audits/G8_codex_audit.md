# Gate G8 Codex Audit Record

- **Verdict:** `PASS_GATE`
- **Gate:** `G8` (Reusable AXI4 UVM 1.2 agent + per-ID scoreboard + compact bundler + Verilator UVM runtime)
- **Branch:** `dv/v2.1`
- **Commit SHA:** `12309fb4ec89aabd315be020dc84c3254175d28e`
- **Auditor:** Codex (`Review LPDDR4 memory controller`)

## Summary of Audit Evidence
- Independently repacked `HEAD`: both `design.sv` (78,011 B) and `testbench.sv` (71,223 B) SHA-256 hashes match `reports/dv/g8_v21_uvm_compact_sha256.txt`.
- `pyslang` UVM elaboration: `0` errors (2 empty-body warnings in vendor UVM source).
- Independent Verilator 5.055 2-state `UVM_NO_DPI` (`--timing --assert --coverage-user`):
  - Seed `202604` (x2): `V21_UVM_PASS`, `79/79`, `max_outst=4`, `trace_hash=0x357b5861`.
  - Seed `202605`: `V21_UVM_PASS`, `trace_hash=0x03f62133`.
  - Negative injections reproduced: `B_BEFORE_W7` (`+INJECT_EARLY_BVALID_RT`) and `3662` SVA failures (`+INJECT_SVA_FAIL_RT`).
  - Watchdog `+WATCHDOG_CYC=300` triggered `GLOBAL_WD` as expected.
- `rtl/*` unchanged; `git diff --check` clean (excluding raw `*.log` with native UVM trailing spaces).
- Note: Verilator 2-state `UVM_NO_DPI` only; no Questa 4-state runtime or closure claim.
