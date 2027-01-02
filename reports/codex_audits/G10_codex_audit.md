# Gate G10 Codex Audit Record

- **Verdict:** `PASS_GATE`
- **Gate:** `G10` (Fixed-denominator 28-bin observation coverage + build/seed-keyed aggregator)
- **Branch:** `dv/v2.1`
- **Commit SHA:** `a8423dcb6fd537feac2f0896dc20c6b926ec7b6c` (HDL/evidence `41fbd95f70101664c22383beacb8554d6fe69455`)
- **Auditor:** Codex (`Review LPDDR4 memory controller`)

## Summary of Audit Evidence
- Compact manifest hashes match (`reports/dv/g10_v21_uvm_compact_sha256.txt`), `pyslang` elaboration clean.
- Independent Verilator 5.055 2-state `UVM_NO_DPI` with passive trace + separate Python predictor:
  - `143/143` × 3 seeds (`202604`, `202605`, `914731`), `429` matched (`219 W`, `210 R`), identical trace hashes (`0x34ade6c4`, `0xcbc0f734`, `0xf5c72bd2`).
  - `26/26` counters recomputed per seed match; both isolated probes confirmed (`F0+AF` forwarding and `0F` fallback with actual DFI RD).
- Aggregator: `28/28` (`100.00%`), rejected duplicates, changed builds, repeated trace with altered seed, invalid/missing counts, fault log, nonempty queue.
- Scope note: fixed observation coverage (`rf_ab`/`rf_pb` are command counts only), not RTL code coverage; Verilator 2-state `UVM_NO_DPI` only.
