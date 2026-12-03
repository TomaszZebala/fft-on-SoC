// fft_ram_tdp.v
// True dual-port RAM (bufor ping-pong), szablon inferencji BRAM z UG901, read-first.
// Odczyt synchroniczny, LATENCY = 1. Przy en = 0 dout jest trzymany (korzysta z tego unloader).

`timescale 1ns/1ps
`default_nettype none

module fft_ram_tdp #(
    parameter integer AW = 9,
    parameter integer DW = 48
)(
    input  wire          clk,
    input  wire          en1,
    input  wire          we1,
    input  wire [AW-1:0] addr1,
    input  wire [DW-1:0] din1,
    output reg  [DW-1:0] dout1,
    input  wire          en2,
    input  wire          we2,
    input  wire [AW-1:0] addr2,
    input  wire [DW-1:0] din2,
    output reg  [DW-1:0] dout2
);
    (* ram_style = "block" *)
    reg [DW-1:0] mem [0:(1<<AW)-1];

    always @(posedge clk) begin
        if (en1) begin
            dout1 <= mem[addr1];
            if (we1)
                mem[addr1] <= din1;
        end
    end

    always @(posedge clk) begin
        if (en2) begin
            dout2 <= mem[addr2];
            if (we2)
                mem[addr2] <= din2;
        end
    end

endmodule

`default_nettype wire
