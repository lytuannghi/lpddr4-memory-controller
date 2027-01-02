# Gate G12 Codex Audit Record

- **Verdict:** `PASS_GATE | G12 | e605315dec787fa7e17ab32450269f977cea48ab | local preview only`
- **Gate:** `G12` (Controlled A/B benchmarks, reproducible local Verilator UVM runner, `v2.1` docs & preview sync)
- **Branch:** `dv/v2.1`
- **Commit SHA:** `e605315dec787fa7e17ab32450269f977cea48ab`
- **Auditor:** Codex (`Review LPDDR4 memory controller`)

## Summary of Audit Evidence
- Reviewer reran `8/8` A/B cases on Windows/Icarus and Linux/Verilator (`ai_burst` `887 -> 1068`, `cpu_mix` `1639 -> 1749`, `random_mix` `2115 -> 2037`, `refresh_and_stall_stress` `1683 -> 1717`). All values match; generator seeds and measurement limits documented.
- Clean Git export of `9cba712` + docs-only delta `e605315` verified. Reran `scripts/run_v21_uvm_verilator.sh` with custom `OUT_DIR`: `143/143` per seed (`202604` replay `0x34ade6c4`, `202605` `0xcbc0f734`, `914731` `0xf5c72bd2`), both negatives detected, parser self-tests passed, G10 merge `28/28` observation bins. Verilator 2-state `UVM_NO_DPI`, no new Questa or RTL code coverage claim. `55/55` existing cocotb regression separately checked.
- Repo hygiene passed on `387` tracked files; source/docs diff check clean excluding raw logs. Frozen RTL tree (`435f1028bb566a3fe3e9e8e2af551871ba5bc2dd`) matches `c55acd0`; no changes to `flow/` or `models/`.
- `README.md`, `docs/EVIDENCE.md`, `docs/REPRODUCE.md` local links and desktop/mobile preview checked (`28` figures, `10` details sections). Hosted GitHub Actions for `v2.1` remains pending push.
