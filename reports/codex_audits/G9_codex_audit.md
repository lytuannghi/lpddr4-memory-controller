# Gate G9 Codex Audit Record

- **Verdict:** `PASS_GATE`
- **Gate:** `G9` (Concurrent 4-outstanding traffic, real AW/W skew, random B/R stalls, non-blocking `AR(Y)`, fail-closed log checker)
- **Branch:** `dv/v2.1`
- **Commit SHA:** `eca0e1fda4ade20ea4fe5caf4b1843aa1aa0e56d`
- **Auditor:** Codex (`Review LPDDR4 memory controller`)

## Summary of Audit Evidence
- Verified frozen `rtl/*`, `reports/dv/g9_v21_uvm_compact_sha256.txt` hashes, elaboration, checker self-test/replay/negatives.
- Independent Verilator 5.055 2-state `UVM_NO_DPI` scratch with passive AXI trace + Python byte-level reference:
  - `130/130` matched per seed `202604` / `202605` / `914731` (hashes `91ef5482` / `93cdac8d` / `e1b1d243`).
  - G9b observed depths `1, 2, 3, 4`, drained `0`; B/R stall cycles `13/98`, `8/75`, `11/95`.
  - `AW -> first W` distances at `2/3/4 CK`: `5/6/9`, `7/9/7`, `7/7/8`.
  - Independent `AR(Y)` completed before `W(X)` across all 3 seeds; out-of-order completions, RAW/WAR/WAW observed, zero data mismatch.
- Checker rejected 12/13 adversarial fixtures (tighten `aw_q=0`, `w_b=0`, `r_b=0` in G10).
- Note: Verilator 2-state `UVM_NO_DPI` only; no Questa 4-state runtime or closure claim.
