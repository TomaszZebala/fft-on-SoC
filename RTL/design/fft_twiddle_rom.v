// fft_twiddle_rom.v
// ROM twiddli W^k, k = 0..N/2-1, Q1.17. Zawartosc z pliku .mem generowanego przez model
// (write_twiddle_mem() w fft_model.py), linia = {re[17:0], im[17:0]}.
// Odczyt synchroniczny, LATENCY = 1.

`timescale 1ns/1ps
`default_nettype none

module fft_twiddle_rom #(
    parameter integer LOG2N   = 9,
    parameter integer W_TW    = 18,
    parameter         MEMFILE = "twiddle_N512.mem"
)(
    input  wire                     clk,
    input  wire                     en,
    input  wire        [LOG2N-2:0]  k,
    output reg  signed [W_TW-1:0]   w_re,
    output reg  signed [W_TW-1:0]   w_im
);
    localparam integer LATENCY = 1;
    localparam integer DEPTH   = 1 << (LOG2N - 1);

    (* rom_style = "block" *)
    reg [2*W_TW-1:0] rom [0:DEPTH-1];

    initial $readmemh(MEMFILE, rom);

    always @(posedge clk) begin
        if (en)
            {w_re, w_im} <= rom[k];
    end

endmodule

`default_nettype wire
