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


WORKLOAD_REGISTRY = {
    "streaming": gen_streaming,
    "stride_l2_conflict": gen_stride_l2_conflict,
    "ai_burst": gen_ai_burst,
    "cpu_mix": gen_cpu_mix,
}
