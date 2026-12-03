// fft_agu.v
// Generator adresow motylkow dla etapu s. Model: python/fft_model.py, agu_stage().
//   top = b z bitem 0 wstawionym na pozycje s-1
//   bot = top + 2^(s-1)
//   k   = (b mod 2^(s-1)) << (LOG2N - s)
// N/2 motylkow na etap, jeden na takt, LATENCY = 2 (start -> pierwszy out_valid).

`timescale 1ns/1ps
`default_nettype none

module fft_agu #(
    parameter integer LOG2N = 9
)(
    input  wire              clk,
    input  wire              rst_n,
    input  wire              start,
    input  wire [3:0]        stage,          // 1..LOG2N
    output reg               out_valid,
    output reg  [LOG2N-1:0]  top,
    output reg  [LOG2N-1:0]  bot,
    output reg  [LOG2N-2:0]  k,
    output reg               byp,
    output reg               out_last
);
    localparam integer LATENCY = 2;
    localparam integer NB      = LOG2N - 1;      // szerokosc licznika b (N/2 motylkow)

    reg             busy;
    reg [NB-1:0]    b;
    reg [LOG2N-1:0] span;                        // 2^(s-1)
    reg [NB-1:0]    mask;                        // span - 1
    reg [3:0]       kshift;                      // LOG2N - s

    // biezacy motylek
    wire [NB-1:0]    lo     = b & mask;
    wire [NB-1:0]    hi     = b & ~mask;
    wire [LOG2N-1:0] top_c  = {hi, 1'b0} | {1'b0, lo};
    wire [NB-1:0]    k_c    = lo << kshift;
    wire             last_c = &b;                // b == N/2 - 1

    always @(posedge clk) begin
        if (!rst_n) begin
            busy      <= 1'b0;
            b         <= {NB{1'b0}};
            span      <= {LOG2N{1'b0}};
            mask      <= {NB{1'b0}};
            kshift    <= 4'd0;
            out_valid <= 1'b0;
            out_last  <= 1'b0;
            top       <= {LOG2N{1'b0}};
            bot       <= {LOG2N{1'b0}};
            k         <= {NB{1'b0}};
            byp       <= 1'b0;
        end
        else begin
            out_valid <= 1'b0;
            out_last  <= 1'b0;
            if (start) begin
                busy   <= 1'b1;
                b      <= {NB{1'b0}};
                span   <= {{(LOG2N-1){1'b0}}, 1'b1} << (stage - 1'b1);
                mask   <= ({{(NB-1){1'b0}}, 1'b1} << (stage - 1'b1)) - 1'b1;
                kshift <= LOG2N[3:0] - stage;
            end
            else if (busy) begin
                out_valid <= 1'b1;
                out_last  <= last_c;
                top       <= top_c;
                bot       <= top_c | span;
                k         <= k_c;
                byp       <= (k_c == {NB{1'b0}});
                b         <= b + 1'b1;
                if (last_c)
                    busy <= 1'b0;
            end
        end
    end

endmodule

`default_nettype wire
