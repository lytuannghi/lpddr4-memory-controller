#!/usr/bin/env python3
"""Fail-closed parser/verifier for Verilator UVM_NO_DPI simulation logs."""
from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

SUMMARY_RX = re.compile(r"^\[V21_SUMMARY\]\s+(.*)$", re.MULTILINE)
KV_RX = re.compile(r"(\w+)=([^\s]+)")
PASS_RX = re.compile(r"^V21_UVM_PASS\s*$", re.MULTILINE)
FAIL_RX = re.compile(r"^V21_UVM_FAIL\s*$", re.MULTILINE)
UVM_MSG_RX = re.compile(r"^UVM_(ERROR|FATAL)\s+(?!:)", re.MULTILINE)
FOOTER_ERR_RX = re.compile(r"^UVM_ERROR\s*:\s*(\d+)\s*$", re.MULTILINE)
FOOTER_FAT_RX = re.compile(r"^UVM_FATAL\s*:\s*(\d+)\s*$", re.MULTILINE)
HASH_RX = re.compile(r"^0x[0-9a-fA-F]{8}$")


def parse_kv_strict(text: str, label: str) -> dict[str, str]:
    kv: dict[str, str] = {}
    for k, v in KV_RX.findall(text):
        if k in kv:
            raise AssertionError(f"{label}: duplicate key {k!r}")
        kv[k] = v
    return kv


def parse_summary(text: str) -> tuple[dict[str, str], int]:
    if not text.strip():
        raise AssertionError("Empty log")
    matches = list(SUMMARY_RX.finditer(text))
    if len(matches) != 1:
        raise AssertionError(f"Expected exactly 1 [V21_SUMMARY], found {len(matches)}")
    m = matches[0]
    kv = parse_kv_strict(m.group(1), "[V21_SUMMARY]")
    return kv, m.end()


def check_footer(text: str, after_pos: int, expect_zero_err: bool) -> None:
    em = list(FOOTER_ERR_RX.finditer(text))
    fm = list(FOOTER_FAT_RX.finditer(text))
    if len(em) != 1 or len(fm) != 1:
        raise AssertionError(f"Missing or duplicate UVM summary footer (err={len(em)}, fat={len(fm)})")
    if em[0].start() < after_pos or fm[0].start() < after_pos:
        raise AssertionError("UVM summary footer appeared before [V21_SUMMARY] (truncated/corrupt log)")
    if int(fm[0].group(1)) != 0:
        raise AssertionError(f"Footer UVM_FATAL={fm[0].group(1)} != 0")
    if expect_zero_err and int(em[0].group(1)) != 0:
        raise AssertionError(f"Footer UVM_ERROR={em[0].group(1)} != 0")


def check_positive_text(text: str, label: str, require_g9: bool) -> dict[str, str]:
    kv, sum_end = parse_summary(text)
    passes = list(PASS_RX.finditer(text))
    fails = list(FAIL_RX.finditer(text))
    if len(passes) != 1 or len(fails) != 0:
        raise AssertionError(f"{label}: expected 1 V21_UVM_PASS & 0 V21_UVM_FAIL (pass={len(passes)}, fail={len(fails)})")
    if passes[0].start() < sum_end:
        raise AssertionError(f"{label}: V21_UVM_PASS appeared before [V21_SUMMARY]")
    if UVM_MSG_RX.search(text):
        raise AssertionError(f"{label}: real UVM_ERROR/UVM_FATAL message found in log")
    check_footer(text, passes[0].end(), expect_zero_err=True)

    if "sb_pass" not in kv or "exp_pass" not in kv:
        raise AssertionError(f"{label}: missing sb_pass or exp_pass in [V21_SUMMARY]")
    sb_pass = int(kv["sb_pass"])
    exp_pass = int(kv["exp_pass"])
    if sb_pass <= 0 or sb_pass != exp_pass:
        raise AssertionError(f"{label}: invalid sb_pass={sb_pass} exp_pass={exp_pass}")
    for zero_k in ("sb_mismatch", "mon_err", "pending", "aw_q", "w_b", "r_b", "uvm_err", "sva_fail", "proc_fail", "dram_err"):
        if zero_k not in kv or int(kv[zero_k]) != 0:
            raise AssertionError(f"{label}: {zero_k}={kv.get(zero_k)} != 0")
    if not HASH_RX.match(kv.get("trace_hash", "")):
        raise AssertionError(f"{label}: invalid trace_hash={kv.get('trace_hash')!r}")
    if require_g9:
        if int(kv.get("g9_max_outst", "0")) != 4:
            raise AssertionError(f"{label}: g9_max_outst={kv.get('g9_max_outst')} != 4")
        for g9_pos in ("g9_b_stall", "g9_r_stall", "g9_skew", "g9_ooo"):
            if int(kv.get(g9_pos, "0")) <= 0:
                raise AssertionError(f"{label}: {g9_pos}={kv.get(g9_pos)} <= 0")
    return kv


def check_positive(path: Path, require_g9: bool) -> dict[str, str]:
    return check_positive_text(path.read_text(encoding="utf-8", errors="replace"), str(path), require_g9)


def run_self_test(sample_pass_path: Path, require_g9: bool) -> None:
    good = sample_pass_path.read_text(encoding="utf-8", errors="replace")
    check_positive_text(good, "selftest_good", require_g9)
    bad_cases = [
        ("empty", ""),
        ("pass_and_fail", good + "\nV21_UVM_FAIL\n"),
        ("truncated_footer", good[: good.rfind("UVM_FATAL")]),
        ("missing_sb_pass", good.replace("sb_pass=", "x_sb=").replace("exp_pass=", "x_ep=")),
        ("nonzero_footer_err", good.replace("UVM_ERROR :    0", "UVM_ERROR :    1")),
        ("real_uvm_err", "UVM_ERROR tb.sv(1) @ 10: uvm_test_top [BAD] err\n" + good),
        ("dup_summary_key", good.replace("sb_pass=", "sb_pass=0 sb_pass=")),
    ]
    for name, txt in bad_cases:
        try:
            check_positive_text(txt, f"selftest_{name}", require_g9)
        except AssertionError:
            continue
        raise AssertionError(f"Self-test failed: {name} was NOT rejected!")
    print("SELF_TEST_OK")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pass-logs", nargs="*", default=[], help="Positive pass logs to verify")
    ap.add_argument("--require-g9", action="store_true")
    ap.add_argument("--same-seed", nargs=2, default=None, help="Two pass logs that must match trace_hash")
    ap.add_argument("--diff-seed", nargs=2, default=None, help="Two pass logs that must differ in trace_hash")
    ap.add_argument("--neg-sva", default=None, help="Negative SVA fail log")
    ap.add_argument("--neg-bvalid", default=None, help="Negative early BVALID fail log")
    ap.add_argument("--self-test", default=None, help="Run negative parser self-tests from a real pass log")
    args = ap.parse_args()

    if not any([args.pass_logs, args.same_seed, args.diff_seed, args.neg_sva, args.neg_bvalid, args.self_test]):
        raise AssertionError("No logs or checks specified on CLI")

    for p in args.pass_logs:
        kv = check_positive(Path(p), args.require_g9)
        print(f"PASS_OK {p}: sb_pass={kv['sb_pass']}/{kv['exp_pass']} g9_max_outst={kv.get('g9_max_outst')} hash={kv['trace_hash']}")

    if args.same_seed:
        k1 = check_positive(Path(args.same_seed[0]), args.require_g9)
        k2 = check_positive(Path(args.same_seed[1]), args.require_g9)
        if k1["trace_hash"] != k2["trace_hash"]:
            raise AssertionError(f"Same-seed hash mismatch: {k1['trace_hash']} != {k2['trace_hash']}")
        print(f"SAME_SEED_OK: {k1['trace_hash']}")

    if args.diff_seed:
        k1 = check_positive(Path(args.diff_seed[0]), args.require_g9)
        k2 = check_positive(Path(args.diff_seed[1]), args.require_g9)
        if k1["trace_hash"] == k2["trace_hash"]:
            raise AssertionError(f"Diff-seed hash unexpectedly identical: {k1['trace_hash']}")
        print(f"DIFF_SEED_OK: {k1['trace_hash']} != {k2['trace_hash']}")

    if args.neg_sva:
        t = Path(args.neg_sva).read_text(encoding="utf-8", errors="replace")
        kv, sum_end = parse_summary(t)
        fails = list(FAIL_RX.finditer(t))
        if PASS_RX.search(t) or len(fails) != 1 or fails[0].start() < sum_end:
            raise AssertionError(f"Negative SVA log missing single V21_UVM_FAIL after summary: {args.neg_sva}")
        check_footer(t, fails[0].end(), expect_zero_err=True)
        if int(kv.get("sva_fail", "0")) <= 0 or "[SVA_FAIL]" not in t:
            raise AssertionError(f"Negative SVA diagnostic missing in {args.neg_sva}")
        print(f"NEG_SVA_OK {args.neg_sva}: sva_fail={kv['sva_fail']}")

    if args.neg_bvalid:
        t = Path(args.neg_bvalid).read_text(encoding="utf-8", errors="replace")
        kv, sum_end = parse_summary(t)
        fails = list(FAIL_RX.finditer(t))
        if PASS_RX.search(t) or len(fails) != 1 or fails[0].start() < sum_end:
            raise AssertionError(f"Negative BVALID log missing single V21_UVM_FAIL after summary: {args.neg_bvalid}")
        check_footer(t, fails[0].end(), expect_zero_err=False)
        if int(kv.get("uvm_err", "0")) <= 0 or "[B_BEFORE_W7]" not in t:
            raise AssertionError(f"Negative early-BVALID diagnostic missing in {args.neg_bvalid}")
        print(f"NEG_BVALID_OK {args.neg_bvalid}: uvm_err={kv['uvm_err']}")

    if args.self_test:
        run_self_test(Path(args.self_test), args.require_g9)


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"FAIL_CLOSED: {exc}", file=sys.stderr)
        sys.exit(1)
