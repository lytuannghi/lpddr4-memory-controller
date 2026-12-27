#!/usr/bin/env python3
"""1:1 FF-keypoint bijection, CTS clock-polarity audit, combinational cut,
and non-vacuous mutation generator for Gate G2b Berkeley ABC `cec` LEC.
"""
import copy
import json
import random
import sys

MASK64 = (1 << 64) - 1
SEQ_TOKENS = ("DFF", "LATCH", "DLATCH", "SDFF", "ADFF")


def eval_gate(ctype, vals):
    a = vals.get("A", 0)
    b = vals.get("B", 0)
    c = vals.get("C", 0)
    d = vals.get("D", 0)
    s = vals.get("S", 0)
    if ctype == "$_BUF_":
        return a
    if ctype == "$_NOT_":
        return (~a) & MASK64
    if ctype == "$_AND_":
        return a & b
    if ctype == "$_NAND_":
        return (~(a & b)) & MASK64
    if ctype == "$_OR_":
        return a | b
    if ctype == "$_NOR_":
        return (~(a | b)) & MASK64
    if ctype == "$_XOR_":
        return a ^ b
    if ctype == "$_XNOR_":
        return (~(a ^ b)) & MASK64
    if ctype == "$_ANDNOT_":
        return a & ((~b) & MASK64)
    if ctype == "$_ORNOT_":
        return a | ((~b) & MASK64)
    if ctype == "$_MUX_":
        return (((~s) & MASK64) & a) | (s & b)
    if ctype == "$_NMUX_":
        return (~((((~s) & MASK64) & a) | (s & b))) & MASK64
    if ctype == "$_AOI3_":
        return (~((a & b) | c)) & MASK64
    if ctype == "$_OAI3_":
        return (~((a | b) & c)) & MASK64
    if ctype == "$_AOI4_":
        return (~((a & b) | (c & d))) & MASK64
    if ctype == "$_OAI4_":
        return (~((a | b) & (c | d))) & MASK64
    raise ValueError(f"Unsupported gate primitive for signature sim: {ctype}")


def is_seq_type(ctype):
    cu = ctype.upper()
    return any(tok in cu for tok in SEQ_TOKENS)


def audit_seq_cells(m, label):
    bad = []
    count = 0
    for cname, cinfo in m["cells"].items():
        ctype = cinfo["type"]
        if is_seq_type(ctype):
            if ctype != "$_DFF_P_":
                bad.append((cname, ctype))
            else:
                count += 1
    if bad:
        raise RuntimeError(f"{label}: found non-$_DFF_P_ sequential cells: {bad[:10]} (total={len(bad)})")
    return count


def build_drv(m):
    drv = {}
    for ci in m["cells"].values():
        if ci["type"] == "$_DFF_P_":
            continue
        pdirs = ci.get("port_directions", {})
        ins = {}
        outs = []
        for pn, bits in ci["connections"].items():
            if pdirs.get(pn) == "output":
                outs.extend(b for b in bits if isinstance(b, int))
            else:
                if bits:
                    ins[pn] = bits[0]
        for ob in outs:
            drv[ob] = (ci["type"], ins)
    return drv


def get_dffs(m):
    bit_names = {}
    for wname, winfo in m["netnames"].items():
        if winfo.get("hide_name", 0):
            continue
        bits = winfo["bits"]
        for i, b in enumerate(bits):
            if isinstance(b, int):
                bit_names.setdefault(b, []).append(f"{wname}[{i}]" if len(bits) > 1 else wname)
    dffs = []
    for cname, cinfo in sorted(m["cells"].items()):
        if cinfo["type"] == "$_DFF_P_":
            cb = cinfo["connections"]["C"][0]
            qb = cinfo["connections"]["Q"][0]
            db = cinfo["connections"]["D"][0]
            dffs.append((cname, cb, qb, db, set(bit_names.get(qb, []))))
    return dffs


def check_clk_polarity(m, dffs, drv, label):
    if "clk" not in m["ports"]:
        raise RuntimeError(f"{label}: missing primary input port 'clk'")
    clk_bits = m["ports"]["clk"]["bits"]
    if len(clk_bits) != 1 or not isinstance(clk_bits[0], int):
        raise RuntimeError(f"{label}: unexpected 'clk' port bits: {clk_bits}")
    clk_bit = clk_bits[0]

    ok = 0
    bad = []
    for cname, cb, _, _, _ in dffs:
        cur = cb
        parity = 0
        seen = set()
        good = False
        while True:
            if cur == clk_bit:
                good = (parity == 0)
                break
            if not isinstance(cur, int) or cur in seen:
                break
            seen.add(cur)
            if cur not in drv:
                break
            ctype, ins = drv[cur]
            if ctype == "$_BUF_":
                cur = ins["A"]
            elif ctype == "$_NOT_":
                parity ^= 1
                cur = ins["A"]
            else:
                break
        if good:
            ok += 1
        else:
            bad.append((cname, cb, parity))
    if bad:
        raise RuntimeError(
            f"{label}: clock polarity audit failed for {len(bad)}/{len(dffs)} FFs; sample={bad[:5]}"
        )
    return ok


def eval_bit(bit, drv, known_vals, memo):
    if bit == "0":
        return 0
    if bit == "1":
        return MASK64
    if isinstance(bit, str):
        return 0
    if bit in memo:
        return memo[bit]
    if bit in known_vals:
        memo[bit] = known_vals[bit]
        return known_vals[bit]
    if bit not in drv:
        memo[bit] = 0
        return 0
    ctype, ins = drv[bit]
    iv = {pn: eval_bit(ib, drv, known_vals, memo) for pn, ib in ins.items()}
    res = eval_gate(ctype, iv)
    memo[bit] = res
    return res


def cut_dffs(m, dffs, indices):
    for k, di in enumerate(indices):
        cname, _, qb, db, _ = dffs[di]
        del m["cells"][cname]
        qname = f"__ffq_{k:04d}"
        dname = f"__ffd_{k:04d}"
        m["ports"][qname] = {"direction": "input", "bits": [qb]}
        m["ports"][dname] = {"direction": "output", "bits": [db]}
        m["netnames"][qname] = {"hide_name": 0, "bits": [qb], "attributes": {}}
        m["netnames"][dname] = {"hide_name": 0, "bits": [db], "attributes": {}}


def find_max_bit(m):
    max_b = 1
    for pinfo in m["ports"].values():
        for b in pinfo["bits"]:
            if isinstance(b, int) and b > max_b:
                max_b = b
    for winfo in m["netnames"].values():
        for b in winfo["bits"]:
            if isinstance(b, int) and b > max_b:
                max_b = b
    for cinfo in m["cells"].values():
        for bits in cinfo["connections"].values():
            for b in bits:
                if isinstance(b, int) and b > max_b:
                    max_b = b
    return max_b


def main():
    if len(sys.argv) != 7:
        sys.stderr.write(
            "Usage: keypoint_cec.py <gold.json> <gate.json> <out_gold_cut.json> "
            "<out_gate_cut.json> <out_gate_mut.json> <label>\n"
        )
        sys.exit(2)

    gold_path, gate_path, out_gold, out_gate, out_mut, label = sys.argv[1:7]

    with open(gold_path, "r", encoding="utf-8") as f:
        dg = json.load(f)
    with open(gate_path, "r", encoding="utf-8") as f:
        ds = json.load(f)

    mg = dg["modules"]["lpddr4_mc_top"]
    ms = ds["modules"]["lpddr4_mc_top"]

    g_seq = audit_seq_cells(mg, f"{label}:gold")
    s_seq = audit_seq_cells(ms, f"{label}:gate")
    if g_seq != s_seq:
        raise RuntimeError(f"{label}: DFF count mismatch gold={g_seq} vs gate={s_seq}")

    gd = get_dffs(mg)
    sd = get_dffs(ms)
    drv_g = build_drv(mg)
    drv_s = build_drv(ms)

    clk_ok_g = check_clk_polarity(mg, gd, drv_g, f"{label}:gold")
    clk_ok_s = check_clk_polarity(ms, sd, drv_s, f"{label}:gate")

    # Stage 1: Exact non-hidden Q net name match
    s_by_name = {}
    for idx, (_, _, _, _, names) in enumerate(sd):
        for n in names:
            s_by_name.setdefault(n, []).append(idx)

    pairs = []
    used_s = set()
    un_g = []
    for gi, (_, _, _, _, names) in enumerate(gd):
        found = None
        for n in sorted(names):
            cands = [x for x in s_by_name.get(n, []) if x not in used_s]
            if len(cands) == 1:
                found = cands[0]
                break
        if found is not None:
            pairs.append((gi, found))
            used_s.add(found)
        else:
            un_g.append(gi)
    un_s = [i for i in range(len(sd)) if i not in used_s]
    name_matched = len(pairs)

    # Stage 2: 64-vector deterministic random simulation signature of D-input cone
    sim_matched = 0
    if un_g or un_s:
        rng = random.Random(20261227)
        val_by_sym = {}

        def get_sym_val(sym):
            if sym not in val_by_sym:
                val_by_sym[sym] = rng.getrandbits(64)
            return val_by_sym[sym]

        known_g, known_s = {}, {}
        for pname, pinfo in mg["ports"].items():
            if pinfo["direction"] == "input":
                for i, b in enumerate(pinfo["bits"]):
                    if isinstance(b, int):
                        known_g[b] = get_sym_val(f"PI:{pname}[{i}]")
        for pname, pinfo in ms["ports"].items():
            if pinfo["direction"] == "input":
                for i, b in enumerate(pinfo["bits"]):
                    if isinstance(b, int):
                        known_s[b] = get_sym_val(f"PI:{pname}[{i}]")
        for k, (gi, si) in enumerate(pairs):
            v = get_sym_val(f"FF:{k}")
            known_g[gd[gi][2]] = v
            known_s[sd[si][2]] = v

        memo_g, memo_s = {}, {}
        s_by_sig = {}
        for si in un_s:
            sig = eval_bit(sd[si][3], drv_s, known_s, memo_s)
            s_by_sig.setdefault(sig, []).append(si)

        still_un = []
        for gi in un_g:
            sig = eval_bit(gd[gi][3], drv_g, known_g, memo_g)
            cands = [x for x in s_by_sig.get(sig, []) if x not in used_s]
            if len(cands) == 1:
                pairs.append((gi, cands[0]))
                used_s.add(cands[0])
                sim_matched += 1
            else:
                still_un.append((gi, len(cands)))

        if still_un or len(pairs) != len(gd):
            raise RuntimeError(
                f"{label}: unmatched FFs remain! matched={len(pairs)}/{len(gd)}, "
                f"still_un={still_un[:10]}"
            )

    cut_dffs(mg, gd, [p[0] for p in pairs])
    cut_dffs(ms, sd, [p[1] for p in pairs])

    rem_g = audit_seq_cells(mg, f"{label}:gold_cut")
    rem_s = audit_seq_cells(ms, f"{label}:gate_cut")
    assert rem_g == 0 and rem_s == 0, f"{label}: sequential cells remain after cut!"

    g_ports = set(mg["ports"].keys())
    s_ports = set(ms["ports"].keys())
    if g_ports != s_ports:
        only_g = sorted(g_ports - s_ports)[:5]
        only_s = sorted(s_ports - g_ports)[:5]
        raise RuntimeError(f"{label}: port set mismatch! only_gold={only_g}, only_gate={only_s}")
    for pn in sorted(g_ports):
        gp = mg["ports"][pn]
        sp = ms["ports"][pn]
        if gp["direction"] != sp["direction"] or len(gp["bits"]) != len(sp["bits"]):
            raise RuntimeError(
                f"{label}: port spec mismatch on {pn}: gold=({gp['direction']},{len(gp['bits'])}) "
                f"vs gate=({sp['direction']},{len(sp['bits'])})"
            )

    with open(out_gold, "w", encoding="utf-8") as f:
        json.dump(dg, f)
    with open(out_gate, "w", encoding="utf-8") as f:
        json.dump(ds, f)

    # Non-vacuous negative mutation copy: invert __ffd_0000
    d_mut = copy.deepcopy(ds)
    m_mut = d_mut["modules"]["lpddr4_mc_top"]
    new_bit = find_max_bit(m_mut) + 1
    orig_bit = m_mut["ports"]["__ffd_0000"]["bits"][0]
    m_mut["cells"]["__mut_inv_0"] = {
        "hide_name": 0,
        "type": "$_NOT_",
        "parameters": {},
        "attributes": {},
        "port_directions": {"A": "input", "Y": "output"},
        "connections": {"A": [orig_bit], "Y": [new_bit]},
    }
    m_mut["ports"]["__ffd_0000"]["bits"] = [new_bit]
    m_mut["netnames"]["__ffd_0000"]["bits"] = [new_bit]
    with open(out_mut, "w", encoding="utf-8") as f:
        json.dump(d_mut, f)

    print(f"label={label}")
    print(f"dff_count={len(gd)}")
    print(f"name_matched={name_matched}")
    print(f"sim_matched={sim_matched}")
    print(f"matched_dffs={len(pairs)}/{len(gd)}")
    print(f"unmatched=0")
    print(f"clk_polarity_ok_gold={clk_ok_g}/{len(gd)}")
    print(f"clk_polarity_ok_gate={clk_ok_s}/{len(sd)}")
    print(f"remaining_seq_after_cut=0")
    print(f"total_ports_checked={len(g_ports)}")
    print(f"mutation_target=__ffd_0000 (inverted via __mut_inv_0)")


if __name__ == "__main__":
    main()
