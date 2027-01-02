# Gate G11 Codex Audit Record

- **Verdict:** `PASS_GATE`
- **Gate:** `G11` (Formal 1-byte `anyconst` `w2r_fwd` harness — BMC + cover witnesses + `MUT_W2R_OLDEST`)
- **Branch:** `dv/v2.1`
- **Commit SHA:** `85fb5c58c6b9ac313b35c636ab7b35c53787e7f0`
- **Auditor:** Codex (`Review LPDDR4 memory controller`)

## Summary of Audit Evidence
- Verified real frozen `rtl/lpddr4_data_pool.v`; reran SymbiYosys `smtbmc bitwuzla` depth `26`.
- `w2r_fwd_bmc` PASS; all 3 `w2r_fwd_cover` witnesses reached at steps `23`/`24` (VCD verified: overlap byte `14 = 0x7f`).
- `MUT_W2R_OLDEST` failed exact assertion `dv/formal/w2r_fwd_formal.sv:207` at step `24` (`byte 54` expected `0xff`, got `0xbf`; `expect fail rc=0`).
- Independent scratch-only 2 extra covers reached at step `23`.
- Scope: bounded 2 older writes + 1 read, symbolic 1 byte (`anyconst k_byte`) and full 64-bit masks, not unbounded arbitrary traffic.
