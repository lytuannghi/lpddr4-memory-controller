import os
import random
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge


def ref_model(a: int, b: int) -> int:
    s = (a + b) & 0xFF
    rot = ((a & 0xF) << 4) | ((b >> 4) & 0xF)
    return (s ^ rot) & 0xFF


@cocotb.test()
async def test_tiny_pipe_smoke(dut):
    """Verify 2-cycle pipeline FF -> logic -> FF with fixed seed."""
    seed = int(os.environ.get("RANDOM_SEED", "12345"))
    rng = random.Random(seed)
    dut._log.info(f"Running tiny_pipe smoke with seed={seed}")

    clock = Clock(dut.clk, 10, unit="ns")
    cocotb.start_soon(clock.start())

    dut.rst_n.value = 0
    dut.in_valid.value = 0
    dut.in_a.value = 0
    dut.in_b.value = 0

    for _ in range(3):
        await RisingEdge(dut.clk)
    assert int(dut.out_valid.value) == 0, "out_valid must be 0 during reset"
    assert int(dut.out_y.value) == 0, "out_y must be 0 during reset"

    dut.rst_n.value = 1
    pipe = [(0, 0), (0, 0)]
    tx_count = 0

    vectors = [
        (1, 0x00, 0x00),
        (1, 0xFF, 0x01),
        (1, 0xAA, 0x55),
        (0, 0x12, 0x34),
    ]
    for _ in range(40):
        vectors.append((rng.randint(0, 1), rng.randint(0, 255), rng.randint(0, 255)))
    vectors.extend([(0, 0, 0), (0, 0, 0), (0, 0, 0)])

    for iv, ia, ib in vectors:
        dut.in_valid.value = iv
        dut.in_a.value = ia
        dut.in_b.value = ib
        await RisingEdge(dut.clk)
        exp_v, exp_y = pipe.pop(0)
        got_v = int(dut.out_valid.value)
        got_y = int(dut.out_y.value)
        assert got_v == exp_v, f"out_valid mismatch: got={got_v} exp={exp_v}"
        assert got_y == exp_y, f"out_y mismatch: got=0x{got_y:02x} exp=0x{exp_y:02x}"
        pipe.append((iv, ref_model(ia, ib) if iv else 0))
        if exp_v:
            tx_count += 1

    dut._log.info(f"PASS: checked {len(vectors)} cycles, {tx_count} valid transactions (seed={seed})")
    assert tx_count >= 10, f"Expected >= 10 valid transactions, got {tx_count}"
