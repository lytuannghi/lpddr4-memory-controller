# Reproduce the controller results

[Project overview](../README.md) · [Evidence and revisions](EVIDENCE.md)

Run the commands from the repository root. Start with a full Git clone. The before/after AXI trace uses commit `a81223d`. A source ZIP or a shallow checkout can omit this revision.

The regression and implementation scripts regenerate logs under `reports/` and reuse simulation directories. Use a separate clean checkout to preserve local experiments. Run the make targets sequentially. Use Linux for the full flow and keep shell scripts LF-terminated.

## Check the top module

Icarus Verilog can elaborate the controller without a simulator testbench. Both switches select the implementation configuration. The default queue depth in the top-level source is two.

```bash
iverilog -g2005 -Irtl -s lpddr4_mc_top -tnull \
  -Plpddr4_mc_top.POOL_LINES=4 -Plpddr4_mc_top.CQ_DEPTH=4 rtl/*.v
```

On Windows PowerShell, quote both overrides and expand the source wildcard explicitly.

```powershell
$sources = (Get-ChildItem rtl/*.v).FullName
iverilog -g2005 -Irtl -s lpddr4_mc_top '-Plpddr4_mc_top.POOL_LINES=4' '-Plpddr4_mc_top.CQ_DEPTH=4' -tnull $sources
```

A zero exit status confirms elaboration. This command generates no simulation trace.

## Run verification

Use GNU Make, a C++ toolchain, Python, cocotb, Verilator, Icarus Verilog, Yosys, SymbiYosys, Z3 and Bitwuzla. The [G4 script](../scripts/run_g4_verify.sh) includes structural checks, four formal harnesses, 51 cocotb cases, five mutations and seven public workloads. The four AXI fairness cases run separately. The individual G3d and G4 targets below are useful for focused reruns and also run in the full script.

```bash
make -j1 -C dv/unit -f Makefile.axi_fairness POOL_LINES=4 CQ_DEPTH=4
make -j1 -C dv/unit -f Makefile.g3d POOL_LINES=4 CQ_DEPTH=4
make -j1 -C dv/unit -f Makefile.g4 POOL_LINES=4 CQ_DEPTH=4
bash scripts/run_g4_verify.sh
```

Compare the result with the [post-fix regression summary](../reports/dv/g6_g4_rerun_summary.md). A mutation passes its qualification check when the expected checker detects the injected fault.

## Reproduce the UVM checks

```bash
python3 scripts/pack_g4_uvm_compact.py
```

The packer writes `design.sv` and `testbench.sv` into `build/g4_uvm_compact/`. Compare the files with the [published SHA-256 hashes](../reports/dv/g6_uvm_compact_sha256.txt). Packing only prepares the source. Simulation requires a simulator with UVM 1.2, SVA and covergroups.

The [passing transcript](../reports/dv/g6_questa_pass1.log) records this command for Siemens Questa 2025.2. Run it from the bundle directory in an environment with the required license.

```bash
(
  cd build/g4_uvm_compact
  qrun -batch -access=rw+/. -uvmhome uvm-1.2 +define+G4_UVM_PASS \
    -timescale 1ns/1ps -mfcu design.sv testbench.sv \
    +UVM_NO_RELNOTES +ntb_random_seed=202604 -do "run -all; exit"
)
```

Check for `G4_UVM_PASS`, 79 matched transactions, zero pending observations and zero mismatches. For the two negative runs, replace `+define+G4_UVM_PASS` with one injection at a time. [INJECT_SVA_FAIL](../reports/dv/g6_questa_sva_fail.log) and [INJECT_EARLY_BVALID](../reports/dv/g6_questa_early_bvalid_fail.log) must produce the expected diagnostics and `G4_UVM_FAIL`. Keep these runs out of positive coverage totals.

## Rebuild the verification matrix

```bash
python3 scripts/gen_g4_critical_bins.py
```

The [matrix generator](../scripts/gen_g4_critical_bins.py) reads the archived post-fix `g6_*` evidence and the workload comparison. It does not automatically import fresh `g4_*` logs. The [matrix](../reports/dv/g4_critical_bins.md) tracks 21 verification checks and two negative tests separately.

## Render the RTL and verification figures

Use Python 3.10+, Pillow and DejaVu Sans with DejaVu Sans Mono on Linux. The RTL renderers also support Arial and Consolas on Windows. Install Yosys 0.72 or `yowasp-yosys==0.72.0.0.post1310` on PATH. Set `YOSYS` to an executable path to override discovery.

```bash
python3 scripts/render_rtl_yosys.py
python3 scripts/render_rtl_arch.py
```

The [Yosys renderer](../scripts/render_rtl_yosys.py) checks the [G6 RTL manifest](../reports/pnr/g6_rtl_sha256.txt), calls [the elaboration script](../scripts/rtl_p4_c4.ys) and verifies the configuration and read-return logic. It stores temporary netlists in `build/rtl_gallery/` and publishes [module statistics](../reports/pnr/rtl_p4_c4.json). The [architecture renderer](../scripts/render_rtl_arch.py) uses hand-authored views of this RTL revision. Recheck its diagrams if the RTL changes.

To generate the DV gallery, use the full verification toolchain above. The trace script creates scratch checkouts under `/tmp/dv_gallery_scratch`, expects a failure on the old arbiter and checks for the starvation diagnostic. The [DV renderer](../scripts/render_g6_dv_views.py) combines the seven simulation traces and two formal witnesses with the checked-in logs.

```bash
bash scripts/gen_dv_traces.sh
TRACES_DIR=/tmp/dv_gallery_scratch/traces FORMAL_DIR=/tmp/dv_gallery_scratch/formal \
  python3 scripts/render_g6_dv_views.py
```

## Reproduce `v2.1` UVM 1.2 (Verilator 2-state `UVM_NO_DPI`)

Use Verilator 5.055+ and an external UVM 1.2 `src/` directory passed via `UVM_SRC` (not committed in the repo). The script packs `design.sv` + `testbench.sv` into `build/v21_uvm_compact/`, derives `BUILD_TAG` from `build/v21_uvm_compact/sha256.txt`, runs seeds `202604` (twice for replay), `202605`, `914731`, and both negative injections (`+INJECT_SVA_FAIL_RT`, `+INJECT_EARLY_BVALID_RT`), then runs fail-closed log and 28-bin coverage checks:

```bash
UVM_SRC=/path/to/uvm-1.2/src bash scripts/run_v21_uvm_verilator.sh
```

**G10 28-bin observation definitions** (positive seeds `202604`, `202605`, `914731` -> `V21_UVM_PASS`; negatives -> `V21_UVM_FAIL`, never merged):
- **Retirement-sampled bins (`dd`, `ds`, `hd`):**
  - `dd_w1..4`, `dd_r1..4` (8 bins): write/read retired with post-ACCEPT outstanding depth `1..4`
  - `ds_wc`, `ds_ws`, `ds_rc`, `ds_rs` (4 bins): write/read clean vs stalled (`valid && !ready`)
  - `hd_n1`, `hd_nm`, `hd_r2`, `hd_rm`, `hd_w2`, `hd_wm`, `hd_a2`, `hd_am` (8 bins): hazard (`NONE` at `1` vs `2..4`; `RAW`/`WAR`/`WAW` at `2` vs `3..4`; `WAR` takes priority over `WAW` if both exist)
- **Event/delta-counted bins (`fm`, `sk`, `rf`):**
  - `fm_wf`, `fm_wp` (2 bins): full (`8xFF`) vs partial write mask at retire
  - `fm_rf`, `fm_rd` (2 bins): isolated Phase 5a/5b `CSR_PERF_W2R_FWD_CNT` and `vif.cov_rd_cnt` delta probes (full-union forward vs DRAM fallback)
  - `sk_eq2`, `sk_gt2` (2 bins): `AW -> first W` gap `==2` vs `>2` measured inside the G9b concurrent window
  - `rf_ab`, `rf_pb` (2 bins): `REFab` and `REFpb` command counts observed on DFI

Note: Verilator `UVM_NO_DPI` is 2-state simulation and does not replace Questa 4-state verification.

## Reproduce `v2.1` Formal `w2r_fwd` and A/B Benchmarks

```bash
# Formal 1-byte anyconst w2r_fwd (depth=26; w2r_fwd_mut.sby expects FAIL rc=0 at w2r_fwd_formal.sv:207)
( cd dv/formal && sby -f w2r_fwd.sby && sby -f w2r_fwd_mut.sby )

# Controlled p4_c4 A/B benchmarks (Timeout OFF vs 64, Equal-Budget REFab vs REFpb)
make -j1 -C dv/unit -f Makefile.g4 POOL_LINES=4 CQ_DEPTH=4 COCOTB_TEST_MODULES=test_v21_ab_bench
```

Hosted CI passed on commit `8e96c5c` in [GitHub Actions run 53332485745](https://github.com/lytuannghi/lpddr4-memory-controller/actions/runs/53332485745) (`p4_c4` unification + 6/6 functional smoke tests: 4 AXI fairness + 2 forwarding; full UVM runs separately); local VM equivalence is recorded in `reports/dv/g7_ci_smoke_vm.log`.

## Rebuild the Sky130A hard macro

The recorded run used Linux, Docker with `ghcr.io/efabless/openlane2:2.3.10`, the Sky130A PDK under `$HOME/.volare`, `sky130_fd_sc_hd`, Yosys/ABC and Icarus Verilog 14.0. Start with a fresh run directory. The ECO scripts use the preceding stage as input. Keep run tags consistent across synthesis, routing, equivalence and simulation.

```bash
# Latest G5-Rerun flow (RTL 4b56a4c, RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds):
# 1) Baseline OpenLane 2.3.10 P&R (g6_v2_p4c4_20mhz)
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz bash scripts/run_g5_openlane.sh
# 2) Hybrid Antenna-0 ECO (g6_v2_p4c4_20mhz_ant0, converges at iter=4)
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds BASE_TAG=g6_v2_p4c4_20mhz RUN_TAG=g6_v2_p4c4_20mhz_ant0 \
  RESET_ECO=1 bash scripts/run_g5_ant0_eco.sh
# 3) Liberty DRV ECO pass 1 (g6_v2_p4c4_20mhz_drv0, reaches 0/0 Liberty on measured cell pins across 9 corners)
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds BASE_TAG=g6_v2_p4c4_20mhz_ant0 RUN_TAG=g6_v2_p4c4_20mhz_drv0 \
  DRV_ITER=1 bash scripts/run_g5_drv_eco.sh
# 4) Formal LEC (synth & postroute + mutation) & 3-Mode GLS on g6_v2_p4c4_20mhz_drv0
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz_drv0 SYNTH_RUN_TAG=g6_v2_p4c4_20mhz \
  bash flow/syn_lec/run_g5_lec.sh
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz_drv0 \
  bash flow/gls/run_g5_gls.sh
```

To render the seven physical views after implementation, use the same run directory, Docker and Python with Pillow.

```bash
RUNS_HOST=$HOME/lpddr4_runs/g6_v2_gds RUN_TAG=g6_v2_p4c4_20mhz_drv0 \
  python3 scripts/render_g6_layout_views.py
```

The [renderer](../scripts/render_g6_layout_views.py) uses the final GDSII for views 1, 6 and 7, and the OpenROAD database for views 2–5 with a DEF cross-check. Large physical artifacts stay outside Git. The [manifest](../reports/pnr/g6_v2_artifacts_sha256.txt) lists hashes from the recorded run.

For the historical pre-fix `drv1` flow, see the [original instructions](https://github.com/lytuannghi/lpddr4-memory-controller/blob/267a49c/README.md) and [G5 review](../reports/codex_audits/G5_codex_audit.md). The current post-fix flow stops after `drv0`.
