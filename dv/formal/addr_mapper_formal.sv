// Formal proof for lpddr4_addr_mapper:
// 1. 2-address no-alias bijection on ALL 4 modes
// 2. Closed-form inverse recovers original 30-bit address identically
// 3. Byte offset [5:0] strictly invariant
// 4. Cover proves all 4 modes produce pairwise distinct mappings (incl. XOR != XOR1)
`include "lpddr4_mc_defs.vh"

module addr_mapper_formal (
    input wire [29:0] a1,
    input wire [29:0] a2,
    input wire [1:0]  sel
);
    wire [14:0] r1, r2;
    wire [2:0]  b1, b2;
    wire [5:0]  c1, c2;
    wire [5:0]  o1, o2;

    lpddr4_addr_mapper u1 (.byte_addr(a1), .map_sel(sel), .row(r1), .bank(b1), .col(c1), .byte_off(o1));
    lpddr4_addr_mapper u2 (.byte_addr(a2), .map_sel(sel), .row(r2), .bank(b2), .col(c2), .byte_off(o2));

    // Closed-form inverse of (r1, b1, c1, o1)
    reg [23:0] inv_line;
    always @(*) begin
        case (sel)
            `MAP_ROBACO:      inv_line = {r1, b1, c1};
            `MAP_ROCOBA:      inv_line = {r1, c1, b1};
            `MAP_ROBACO_XOR:  inv_line = {r1, b1 ^ r1[2:0], c1};
            `MAP_ROBACO_XOR1: inv_line = {r1, b1 ^ r1[3:1], c1};
            default:          inv_line = {r1, b1, c1};
        endcase
    end

    // Distinctness instances across all 4 modes on a1
    wire [14:0] r_m0, r_m1, r_m2, r_m3;
    wire [2:0]  b_m0, b_m1, b_m2, b_m3;
    wire [5:0]  c_m0, c_m1, c_m2, c_m3;
    wire [5:0]  o_m0, o_m1, o_m2, o_m3;
    lpddr4_addr_mapper m0 (.byte_addr(a1), .map_sel(`MAP_ROBACO),      .row(r_m0), .bank(b_m0), .col(c_m0), .byte_off(o_m0));
    lpddr4_addr_mapper m1 (.byte_addr(a1), .map_sel(`MAP_ROCOBA),      .row(r_m1), .bank(b_m1), .col(c_m1), .byte_off(o_m1));
    lpddr4_addr_mapper m2 (.byte_addr(a1), .map_sel(`MAP_ROBACO_XOR),  .row(r_m2), .bank(b_m2), .col(c_m2), .byte_off(o_m2));
    lpddr4_addr_mapper m3 (.byte_addr(a1), .map_sel(`MAP_ROBACO_XOR1), .row(r_m3), .bank(b_m3), .col(c_m3), .byte_off(o_m3));

    always @(*) begin
        // 1. Byte offset strictly invariant
        assert(o1 == a1[5:0]);
        assert(o2 == a2[5:0]);
        // 2. Closed-form inverse
        assert({inv_line, o1} == a1);
        // 3. 2-address no-alias bijection
        if (a1 != a2)
            assert({r1, b1, c1, o1} != {r2, b2, c2, o2});
        // 4. Anti-vacuity covers proving all 4 modes are pairwise distinct
        cover({r_m0, b_m0, c_m0} != {r_m1, b_m1, c_m1} &&
              {r_m0, b_m0, c_m0} != {r_m2, b_m2, c_m2} &&
              {r_m0, b_m0, c_m0} != {r_m3, b_m3, c_m3} &&
              {r_m1, b_m1, c_m1} != {r_m2, b_m2, c_m2} &&
              {r_m1, b_m1, c_m1} != {r_m3, b_m3, c_m3} &&
              {r_m2, b_m2, c_m2} != {r_m3, b_m3, c_m3});
        cover(b_m2 != b_m3);
    end
endmodule
