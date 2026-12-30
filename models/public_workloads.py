"""Self-authored public synthetic memory workload generators for LPDDR4 MC DV.

Completely clean-room synthetic patterns (no external/private traces):
  - streaming          : sequential 64 B lines across banks/cols (row-hit heavy)
  - stride_l2_conflict : 4 KiB / row-stride accesses hitting same bank different rows (conflict heavy)
  - ai_burst           : tiled 4x read/write bursts spanning multiple banks (mixed bandwidth)
  - cpu_mix            : pseudo-random 70% read / 30% write with partial spatial locality
"""
from __future__ import annotations

import random
from dataclasses import dataclass

LINE_BYTES = 64
ROW_BYTES = 4096  # 64 lines/row
BANK_STRIDE = 512 # RoBaCo: bank[2:0] = addr[14:12] = 4 KiB? Wait: line=addr[29:6], bank=line[8:6]=addr[14:12]!
# For RoBaCo (mode 0): col = addr[11:6] (64 lines), bank = addr[14:12] (8 banks), row = addr[29:15]
ROBACO_BANK_SHIFT = 12
ROBACO_ROW_SHIFT = 15


@dataclass(frozen=True)
class MemReq:
    is_write: bool
    addr: int
    req_id: int
    wdata: bytes = b""
    wstrb: int = (1 << 64) - 1


def _make_line(rng: random.Random, addr: int, seq: int) -> bytes:
    seed_val = (addr ^ (seq * 0x9E3779B97F4A7C15)) & ((1 << 64) - 1)
    out = bytearray(LINE_BYTES)
    for beat in range(8):
        val = (seed_val + beat * 0x0101010101010101) & ((1 << 64) - 1)
        out[beat * 8 : (beat + 1) * 8] = val.to_bytes(8, "little")
    return bytes(out)


def gen_streaming(count: int = 32, seed: int = 101) -> list[MemReq]:
    """Sequential writes then reads across 1 row (high row-hit rate)."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    base = 0x0000_0000
    for i in range(count // 2):
        addr = base + (i % 16) * LINE_BYTES
        reqs.append(MemReq(True, addr, i & 0xF, _make_line(rng, addr, i)))
    for i in range(count // 2):
        addr = base + (i % 16) * LINE_BYTES
        reqs.append(MemReq(False, addr, (i + 4) & 0xF))
    return reqs


def gen_stride_l2_conflict(count: int = 32, seed: int = 202) -> list[MemReq]:
    """Stride = 32 KiB (8 banks * 4 KiB) forces repeated same-bank row conflicts in RoBaCo."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    stride = 8 * ROW_BYTES  # 32 KiB: identical bank & col, different row!
    for i in range(count // 2):
        addr = ((i % 8) * stride) & 0x3FFF_FFC0
        reqs.append(MemReq(True, addr, i & 0xF, _make_line(rng, addr, i)))
    for i in range(count // 2):
        addr = ((i % 8) * stride) & 0x3FFF_FFC0
        reqs.append(MemReq(False, addr, (i + 1) & 0xF))
    return reqs


def gen_ai_burst(count: int = 40, seed: int = 303) -> list[MemReq]:
    """Multi-bank tiled burst pattern mimicking matrix/tensor streaming (4 banks x row tiles)."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    for i in range(count):
        bank = i % 4
        tile = (i // 4) % 5
        addr = (bank << ROBACO_BANK_SHIFT) | (tile * LINE_BYTES)
        is_wr = (i % 5) in (0, 1)
        data = _make_line(rng, addr, i) if is_wr else b""
        reqs.append(MemReq(is_wr, addr, bank, data))
    return reqs


def gen_cpu_mix(count: int = 48, seed: int = 404) -> list[MemReq]:
    """70% read / 30% write mix with hot working set across 8 banks + row conflicts."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    hot_addrs = [
        (b << ROBACO_BANK_SHIFT) | (r << ROBACO_ROW_SHIFT) | (c * LINE_BYTES)
        for b in range(8)
        for r in (0, 1)
        for c in (0, 1)
    ]
    # Prime first 8 slots so reads observe deterministic written values
    for i in range(8):
        addr = hot_addrs[i]
        reqs.append(MemReq(True, addr, i & 0xF, _make_line(rng, addr, i)))
    for i in range(8, count):
        addr = rng.choice(hot_addrs)
        is_wr = rng.random() < 0.30
        rid = rng.randrange(0, 8)
        data = _make_line(rng, addr, i) if is_wr else b""
        reqs.append(MemReq(is_wr, addr, rid, data))
    return reqs


def gen_random_mix(count: int = 64, seed: int = 505) -> list[MemReq]:
    """Deterministic pseudo-random 50/50 read/write across 8 banks, 4 rows, 4 cols with varied IDs."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    # Prime 8 lines across banks so initial reads hit known values
    for b in range(8):
        addr = (b << ROBACO_BANK_SHIFT)
        reqs.append(MemReq(True, addr, b, _make_line(rng, addr, b)))
    for i in range(8, count):
        bank = rng.randrange(0, 8)
        row = rng.randrange(0, 4)
        col = rng.randrange(0, 4)
        addr = (row << ROBACO_ROW_SHIFT) | (bank << ROBACO_BANK_SHIFT) | (col * LINE_BYTES)
        is_wr = rng.random() < 0.50
        rid = rng.randrange(0, 16)
        data = _make_line(rng, addr, i) if is_wr else b""
        reqs.append(MemReq(is_wr, addr, rid, data))
    return reqs


def gen_refresh_stall_stress(count: int = 40, seed: int = 606) -> list[MemReq]:
    """Multi-bank mixed traffic intended to run under short tREFI + periodic AXI stalls."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    for b in range(4):
        addr = (b << ROBACO_BANK_SHIFT)
        reqs.append(MemReq(True, addr, b, _make_line(rng, addr, b)))
    for i in range(4, count):
        bank = i % 8
        row = (i // 8) % 2
        col = (i // 2) % 4
        addr = (row << ROBACO_ROW_SHIFT) | (bank << ROBACO_BANK_SHIFT) | (col * LINE_BYTES)
        is_wr = (i % 3) == 0
        data = _make_line(rng, addr, i) if is_wr else b""
        reqs.append(MemReq(is_wr, addr, i & 0xF, data))
    return reqs


WORKLOAD_REGISTRY = {
    "streaming": gen_streaming,
    "stride_l2_conflict": gen_stride_l2_conflict,
    "ai_burst": gen_ai_burst,
    "cpu_mix": gen_cpu_mix,
    "random_mix": gen_random_mix,
    "refresh_and_stall_stress": gen_refresh_stall_stress,
}


def gen_sparse_bank_conflict(count: int = 16, gap_cycles: int = 96, seed: int = 707) -> list[tuple[MemReq, int]]:
    """Gap-aware sparse workload hitting same bank, alternating rows after idle gaps > T.

    Demonstrates the primary latency win of idle-row timeout T: precharging during the
    idle gap converts ROW_MISS (needs PRE+tRP+ACT+tRCD) into ROW_EMPTY (ACT+tRCD only).
    """
    rng = random.Random(seed)
    out: list[tuple[MemReq, int]] = []
    # Prime 2 rows in bank 0 first so subsequent reads observe deterministic data
    for r in (0, 1):
        addr = (r << ROBACO_ROW_SHIFT)
        out.append((MemReq(True, addr, r, _make_line(rng, addr, r)), 0))
    for i in range(count):
        row = i & 1
        addr = (row << ROBACO_ROW_SHIFT)
        is_wr = (i % 4 == 3)
        data = _make_line(rng, addr, 100 + i) if is_wr else b""
        out.append((MemReq(is_wr, addr, (i + 2) & 0xF, data), gap_cycles))
    return out


def gen_sparse_row_hit(count: int = 16, gap_cycles: int = 96, seed: int = 808) -> list[tuple[MemReq, int]]:
    """Gap-aware sparse workload hitting the SAME row/bank after idle gaps > T.

    Demonstrates the honest trade-off of idle-row timeout T: premature precharge converts
    ROW_HIT (CAS only) into ROW_EMPTY (ACT+tRCD+CAS), adding latency when locality spans > T.
    """
    rng = random.Random(seed)
    out: list[tuple[MemReq, int]] = []
    base = 0x0000_0000
    for c in range(4):
        addr = base + c * LINE_BYTES
        out.append((MemReq(True, addr, c, _make_line(rng, addr, c)), 0))
    for i in range(count):
        addr = base + (i % 4) * LINE_BYTES
        is_wr = (i % 4 == 3)
        data = _make_line(rng, addr, 200 + i) if is_wr else b""
        out.append((MemReq(is_wr, addr, (i + 4) & 0xF, data), gap_cycles))
    return out


GAP_WORKLOAD_REGISTRY = {
    "sparse_bank_conflict": gen_sparse_bank_conflict,
    "sparse_row_hit": gen_sparse_row_hit,
}


def gen_rw_turnaround_mix(count: int = 64, seed: int = 909) -> list[MemReq]:
    """Clean-room alternating R/W workload across 4 open banks (row 0) stressing R2W/W2R turnaround."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    # Prime 4 banks x 4 cols so reads hit deterministic data on open rows
    for b in range(4):
        addr = (b << ROBACO_BANK_SHIFT)
        reqs.append(MemReq(True, addr, b, _make_line(rng, addr, b)))
    for i in range(4, count):
        bank = i % 4
        # Alternating 1R/1W across distinct columns so writes and reads compete without RAW hazard
        is_wr = (i % 2) == 1
        col = (2 + (i // 4) % 4) if is_wr else ((i // 4) % 2)
        addr = (bank << ROBACO_BANK_SHIFT) | (col * LINE_BYTES)
        rid = (i & 0x7) if is_wr else (8 + (i & 0x7))
        data = _make_line(rng, addr, 300 + i) if is_wr else b""
        reqs.append(MemReq(is_wr, addr, rid, data))
    return reqs


G3B_WORKLOAD_REGISTRY = {
    "rw_turnaround_mix": gen_rw_turnaround_mix,
}


def gen_multi_bank_stream_long(count: int = 192, seed: int = 1010) -> list[MemReq]:
    """Long 8-bank streaming + periodic row-switch mix spanning >5,000 CK (triggers nominal tREFI=4164)."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    # Prime 8 banks x 2 cols first
    for b in range(8):
        addr = (b << ROBACO_BANK_SHIFT)
        reqs.append(MemReq(True, addr, b, _make_line(rng, addr, b)))
    for i in range(8, count):
        bank = i % 8
        row = (i // 32) % 2
        col = (i // 8) % 4
        addr = (row << ROBACO_ROW_SHIFT) | (bank << ROBACO_BANK_SHIFT) | (col * LINE_BYTES)
        is_wr = (i % 4) == 0
        rid = (i & 0x7) if is_wr else (8 + (i & 0x7))
        data = _make_line(rng, addr, 500 + i) if is_wr else b""
        reqs.append(MemReq(is_wr, addr, rid, data))
    return reqs


G3C_WORKLOAD_REGISTRY = {
    "multi_bank_stream_long": gen_multi_bank_stream_long,
}


def gen_raw_producer_consumer(count: int = 64, seed: int = 1111) -> list[MemReq]:
    """Producer-consumer RAW workload mixing full & overlapping partial writes followed immediately by reads."""
    rng = random.Random(seed)
    reqs: list[MemReq] = []
    full_mask = (1 << 64) - 1
    half_lo = (1 << 32) - 1
    half_hi = full_mask ^ half_lo
    mid_ov = ((1 << 32) - 1) << 16  # overlaps both halves [16..47]
    for i in range(count // 2):
        bank = i % 4
        col = (i // 4) % 2
        addr = (bank << ROBACO_BANK_SHIFT) | (col * LINE_BYTES)
        # Alternate full-mask producer + overlapping pair producer
        if i % 3 == 0:
            reqs.append(MemReq(True, addr, i & 0x7, _make_line(rng, addr, 700 + i), full_mask))
            reqs.append(MemReq(False, addr, 8 + (i & 0x7)))
        elif i % 3 == 1:
            reqs.append(MemReq(True, addr, i & 0x7, _make_line(rng, addr, 800 + i), half_lo | mid_ov))
            reqs.append(MemReq(False, addr, 8 + (i & 0x7)))
        else:
            reqs.append(MemReq(True, addr, i & 0x7, _make_line(rng, addr, 900 + i), half_hi | mid_ov))
            reqs.append(MemReq(False, addr, 8 + (i & 0x7)))
    return reqs


G3D_WORKLOAD_REGISTRY = {
    "raw_producer_consumer": gen_raw_producer_consumer,
}
