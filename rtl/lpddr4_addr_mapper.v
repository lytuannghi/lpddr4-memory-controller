// Bijective address mapper: [29:6] (24-bit line_addr) -> {row[14:0], bank[2:0], col[5:0]}
// Byte offset addr[5:0] is strictly invariant and never XORed.
`include "lpddr4_mc_defs.vh"

module lpddr4_addr_mapper (
    input  wire [29:0] byte_addr,
    input  wire [1:0]  map_sel,
    output reg  [14:0] row,
    output reg  [2:0]  bank,
    output reg  [5:0]  col,
    output wire [5:0]  byte_off
);
    wire [23:0] line_addr;

    assign line_addr = byte_addr[29:6];
    assign byte_off  = byte_addr[5:0];

    always @(*) begin
        row  = line_addr[23:9];
        bank = line_addr[8:6];
        col  = line_addr[5:0];
        case (map_sel)
            `MAP_ROBACO: begin
                row  = line_addr[23:9];
                bank = line_addr[8:6];
                col  = line_addr[5:0];
            end
            `MAP_ROCOBA: begin
                row  = line_addr[23:9];
                col  = line_addr[8:3];
                bank = line_addr[2:0];
            end
            `MAP_ROBACO_XOR: begin
                row  = line_addr[23:9];
                bank = line_addr[8:6] ^ line_addr[11:9];
                col  = line_addr[5:0];
            end
            `MAP_ROBACO_XOR1: begin
                row  = line_addr[23:9];
                bank = line_addr[8:6] ^ line_addr[12:10];
                col  = line_addr[5:0];
            end
            default: begin
                row  = line_addr[23:9];
                bank = line_addr[8:6];
                col  = line_addr[5:0];
            end
        endcase
    end
endmodule
