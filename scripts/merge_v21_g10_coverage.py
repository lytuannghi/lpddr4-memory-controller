#!/usr/bin/env python3
"""Fail-closed, build-keyed & seed-keyed Gate G10 cross-coverage aggregator."""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

from check_v21_verilator_log import check_positive_text, parse_kv_strict

COV_RX = re.compile(r"^\[V21_G10_COV\]\s+(.*)$", re.MULTILINE)
KV_RX = re.compile(r"(\w+)=([^\s]+)")

G10_BINS = [
    "dd_w1", "dd_w2", "dd_w3", "dd_w4",
    "dd_r1", "dd_r2", "dd_r3", "dd_r4",
    "ds_wc", "ds_ws", "ds_rc", "ds_rs",
    "hd_n1", "hd_nm", "hd_r2", "hd_rm", "hd_w2", "hd_wm", "hd_a2", "hd_am",
    "fm_wf", "fm_wp", "fm_rf", "fm_rd",
    "sk_eq2", "sk_gt2",
    "rf_ab", "rf_pb",
]
CRITICAL_BINS = set(G10_BINS)


def build_tag_from_manifest(manifest_path: Path) -> str:
    lines = [ln.strip() for ln in manifest_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    hashes: dict[str, str] = {}
    for ln in lines:
        parts = ln.split()
        if len(parts) >= 2:
            hashes[parts[1]] = parts[0]
    if "design.sv" not in hashes or "testbench.sv" not in hashes:
        raise AssertionError(f"Invalid manifest {manifest_path}")
    return f"{hashes['design.sv'][:16]}_{hashes['testbench.sv'][:16]}"


def parse_cov_line(text: str, label: str) -> dict[str, str]:
    matches = list(COV_RX.finditer(text))
    if len(matches) != 1:
        raise AssertionError(f"{label}: expected 1 [V21_G10_COV], found {len(matches)}")
    kv = parse_kv_strict(matches[0].group(1), f"{label} [V21_G10_COV]")
    for b in G10_BINS:
        if b not in kv:
            raise AssertionError(f"{label}: missing coverage bin {b!r}")
    return kv


def aggregate_texts(items: list[tuple[str, str]], expected_build_tag: str, min_valid_pct: float) -> tuple[dict[str, int], list[dict[str, str]]]:
    if not items:
        raise AssertionError("No positive logs provided")
    totals: dict[str, int] = {b: 0 for b in G10_BINS}
    seen_seeds: set[int] = set()
    seen_hashes: set[str] = set()
    per_seed: list[dict[str, str]] = []

    for label, text in items:
        summary_kv = check_positive_text(text, label, require_g9=True)
        cov_kv = parse_cov_line(text, label)
        if cov_kv.get("build_tag") != expected_build_tag:
            raise AssertionError(f"{label}: build_tag={cov_kv.get('build_tag')!r} != {expected_build_tag!r}")
        seed_str = cov_kv.get("seed", "")
        if not re.fullmatch(r"\d+", seed_str) or int(seed_str) <= 0:
            raise AssertionError(f"{label}: non-numeric or non-positive seed={seed_str!r}")
        seed_num = int(seed_str)
        if seed_num in seen_seeds:
            raise AssertionError(f"{label}: duplicate seed={seed_num}")
        seen_seeds.add(seed_num)

        th = summary_kv["trace_hash"]
        if th in seen_hashes:
            raise AssertionError(f"{label}: duplicate trace_hash={th}")
        seen_hashes.add(th)

        for b in G10_BINS:
            v = int(cov_kv[b])
            if v < 0:
                raise AssertionError(f"{label}: negative bin count {b}={v}")
            totals[b] += v

        sb_pass = int(summary_kv["sb_pass"])
        sum_dd_w = sum(int(cov_kv[b]) for b in ("dd_w1", "dd_w2", "dd_w3", "dd_w4"))
        sum_dd = sum_dd_w + sum(int(cov_kv[b]) for b in ("dd_r1", "dd_r2", "dd_r3", "dd_r4"))
        sum_ds = sum(int(cov_kv[b]) for b in ("ds_wc", "ds_ws", "ds_rc", "ds_rs"))
        sum_hd = sum(int(cov_kv[b]) for b in ("hd_n1", "hd_nm", "hd_r2", "hd_rm", "hd_w2", "hd_wm", "hd_a2", "hd_am"))
        if sum_dd != sb_pass or sum_ds != sb_pass or sum_hd != sb_pass:
            raise AssertionError(
                f"{label}: bin totals mismatch sb_pass={sb_pass} (dd={sum_dd}, ds={sum_ds}, hd={sum_hd})"
            )
        if int(cov_kv["fm_wf"]) + int(cov_kv["fm_wp"]) != sum_dd_w:
            raise AssertionError(f"{label}: fm_wf+fm_wp != sum(dd_w1..4)")
        if int(cov_kv["fm_rf"]) not in (0, 1) or int(cov_kv["fm_rd"]) not in (0, 1):
            raise AssertionError(f"{label}: fm_rf/fm_rd must be 0 or 1 for isolated probes")
        if int(cov_kv["sk_eq2"]) + int(cov_kv["sk_gt2"]) != int(summary_kv["g9_skew"]):
            raise AssertionError(f"{label}: sk_eq2+sk_gt2 != g9_skew")

        per_seed.append({"label": label, "seed": seed_str, "cg_cov": summary_kv.get("cg_cov", "NA"), "trace_hash": th})

    hit = sum(1 for b in G10_BINS if totals[b] > 0)
    pct = 100.0 * hit / len(G10_BINS)
    miss_crit = [b for b in sorted(CRITICAL_BINS) if totals[b] <= 0]
    if miss_crit:
        raise AssertionError(f"Missing critical bins: {miss_crit}")
    if pct < min_valid_pct:
        raise AssertionError(f"Valid bin coverage {pct:.2f}% < {min_valid_pct:.2f}%")
    return totals, per_seed


def run_self_test(sample_path: Path, expected_build_tag: str) -> None:
    good = sample_path.read_text(encoding="utf-8", errors="replace")
    bad_cases = [
        ("missing_bin", good.replace("sk_gt2=", "sk_xx=")),
        ("wrong_build", good.replace(f"build_tag={expected_build_tag}", "build_tag=deadbeef_cafebabe")),
        ("negative_log", good.replace("V21_UVM_PASS", "V21_UVM_FAIL")),
        ("dup_cov_key", good.replace("dd_w1=", "dd_w1=0 dd_w1=")),
        ("fm_wf_wp_mismatch", good.replace("fm_wf=14", "fm_wf=13")),
        ("fm_rf_gt1", good.replace("fm_rf=1", "fm_rf=2")),
        ("skew_mismatch", good.replace("sk_eq2=5", "sk_eq2=4")),
    ]
    for name, txt in bad_cases:
        try:
            aggregate_texts([(name, txt)], expected_build_tag, 95.0)
        except AssertionError:
            continue
        raise AssertionError(f"Self-test failed: {name} was NOT rejected")
    # Duplicate seed rejection
    try:
        aggregate_texts([("dup1", good), ("dup2", good)], expected_build_tag, 95.0)
    except AssertionError:
        print("G10_COV_SELF_TEST_OK")
        return
    raise AssertionError("Self-test failed: duplicate seed was NOT rejected")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--logs", nargs="+", required=True)
    ap.add_argument("--min-valid-pct", type=float, default=95.0)
    ap.add_argument("--out-report", default=None)
    ap.add_argument("--self-test", action="store_true")
    args = ap.parse_args()

    btag = build_tag_from_manifest(Path(args.manifest))
    items = [(p, Path(p).read_text(encoding="utf-8", errors="replace")) for p in args.logs]
    totals, per_seed = aggregate_texts(items, btag, args.min_valid_pct)
    if args.self_test:
        run_self_test(Path(args.logs[0]), btag)

    hit = sum(1 for b in G10_BINS if totals[b] > 0)
    pct = 100.0 * hit / len(G10_BINS)
    lines = [
        f"# Gate G10 Cross-Coverage Closure Report (Verilator 5.055 2-state UVM_NO_DPI)",
        f"- **Build tag:** `{btag}` (from `{args.manifest}`)",
        f"- **Observation bins hit:** `{hit}/{len(G10_BINS)}` (`{pct:.2f}%`, critical `100.00%`)",
        f"- **Per-seed summaries (`cg_cov` reported separately, never averaged):**",
    ]
    for s in per_seed:
        lines.append(f"  - seed `{s['seed']}` (`{s['label']}`): `cg_cov={s['cg_cov']}%`, `trace_hash={s['trace_hash']}`")
    lines.append("")
    lines.append("| Bin | Observed Count |")
    lines.append("|---|---|")
    for b in G10_BINS:
        lines.append(f"| `{b}` | {totals[b]} |")
    report = "\n".join(lines) + "\n"
    if args.out_report:
        Path(args.out_report).write_text(report, encoding="utf-8")
    print(f"G10_COV_PASS: build_tag={btag} hit={hit}/{len(G10_BINS)} ({pct:.2f}%) seeds={[s['seed'] for s in per_seed]}")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"G10_COV_FAIL: {exc}", file=sys.stderr)
        sys.exit(1)
