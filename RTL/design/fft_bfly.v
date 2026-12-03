// fft_bfly.v
// Motylek radix-2 DIT. Model: python/fft_model.py, bfly().
//   t  = round_conv(W * b)    (jedno zaokraglenie po sumie iloczynow)
//   x0 = a + t
//   x1 = a - t
//   byp = 1 (k = 0): t = b, bo W^0 = +1.0 nie miesci sie w Q1.17
//
// Pipeline bez stalli, LATENCY = 5:
//   S0 wejscia | S1 iloczyny | S2 suma/roznica | S3 zaokraglenie | S4 a +/- t
// tag przechodzi przez pipeline razem z danymi (w topie: adresy zapisu + last).
// Bez saturacji, przy wejsciu int12 wynik miesci sie w W_D = 24.

`timescale 1ns/1ps
`default_nettype none

module fft_bfly #(
    parameter integer W_D   = 24,
    parameter integer W_TW  = 18,
    parameter integer TAG_W = 1
)(
    input  wire                     clk,
    input  wire                     rst_n,
    input  wire                     in_valid,
    input  wire                     in_byp,
    input  wire signed [W_D-1:0]    a_re,
    input  wire signed [W_D-1:0]    a_im,
    input  wire signed [W_D-1:0]    b_re,
    input  wire signed [W_D-1:0]    b_im,
    input  wire signed [W_TW-1:0]   w_re,
    input  wire signed [W_TW-1:0]   w_im,
    input  wire        [TAG_W-1:0]  in_tag,
    output reg                      out_valid,
    output reg  signed [W_D-1:0]    x0_re,
    output reg  signed [W_D-1:0]    x0_im,
    output reg  signed [W_D-1:0]    x1_re,
    output reg  signed [W_D-1:0]    x1_im,
    output reg         [TAG_W-1:0]  out_tag
);
    localparam integer LATENCY = 5;
    localparam integer FRAC    = W_TW - 1;
    localparam integer M_W     = W_D + W_TW;          // iloczyn 24x18 = 42
    localparam integer P_W     = M_W + 1;             // suma dwoch iloczynow = 43
    localparam integer Q_W     = P_W - FRAC;          // czesc calkowita = 26
    localparam [FRAC-1:0] HALF = {1'b1, {(FRAC-1){1'b0}}};

    // S0
    reg                    v0;
    reg                    byp0;
    reg signed [W_D-1:0]   ar0;
    reg signed [W_D-1:0]   ai0;
    reg signed [W_D-1:0]   br0;
    reg signed [W_D-1:0]   bi0;
    reg signed [W_TW-1:0]  wr0;
    reg signed [W_TW-1:0]  wi0;
    reg        [TAG_W-1:0] tag0;

    // S1
    reg                    v1;
    reg                    byp1;
    reg signed [M_W-1:0]   m_rr;
    reg signed [M_W-1:0]   m_ii;
    reg signed [M_W-1:0]   m_ri;
    reg signed [M_W-1:0]   m_ir;
    reg signed [W_D-1:0]   ar1;
    reg signed [W_D-1:0]   ai1;
    reg signed [W_D-1:0]   br1;
    reg signed [W_D-1:0]   bi1;
    reg        [TAG_W-1:0] tag1;

    // S2
    reg                    v2;
    reg                    byp2;
    reg signed [P_W-1:0]   p_re;
    reg signed [P_W-1:0]   p_im;
    reg signed [W_D-1:0]   ar2;
    reg signed [W_D-1:0]   ai2;
    reg signed [W_D-1:0]   br2;
    reg signed [W_D-1:0]   bi2;
    reg        [TAG_W-1:0] tag2;

    // S3
    reg                    v3;
    reg signed [Q_W-1:0]   t_re;
    reg signed [Q_W-1:0]   t_im;
    reg signed [W_D-1:0]   ar3;
    reg signed [W_D-1:0]   ai3;
    reg        [TAG_W-1:0] tag3;

    // zaokraglenie do parzystej (round half to even)
    function signed [Q_W-1:0] rnd;
        input signed [P_W-1:0] p;
        reg   signed [Q_W-1:0] q;
        reg          [FRAC-1:0] r;
        begin
            q = p[P_W-1:FRAC];
            r = p[FRAC-1:0];
            rnd = q + {{(Q_W-1){1'b0}}, ((r > HALF) || ((r == HALF) && q[0]))};
        end
    endfunction

    // S4 liczone na Q_W bitach, wynik obciety do W_D
    wire signed [Q_W-1:0] s_re = ar3 + t_re;
    wire signed [Q_W-1:0] s_im = ai3 + t_im;
    wire signed [Q_W-1:0] d_re = ar3 - t_re;
    wire signed [Q_W-1:0] d_im = ai3 - t_im;

    always @(posedge clk) begin
        if (!rst_n) begin
            v0        <= 1'b0;
            v1        <= 1'b0;
            v2        <= 1'b0;
            v3        <= 1'b0;
            out_valid <= 1'b0;
        end
        else begin
            v0        <= in_valid;
            v1        <= v0;
            v2        <= v1;
            v3        <= v2;
            out_valid <= v3;
        end
    end

    // dane bez resetu (zeby weszly w rejestry DSP)
    always @(posedge clk) begin
        // S0
        byp0 <= in_byp;
        tag0 <= in_tag;
        ar0  <= a_re;
        ai0  <= a_im;
        br0  <= b_re;
        bi0  <= b_im;
        wr0  <= w_re;
        wi0  <= w_im;
        // S1
        m_rr <= br0 * wr0;
        m_ii <= bi0 * wi0;
        m_ri <= br0 * wi0;
        m_ir <= bi0 * wr0;
        byp1 <= byp0;
        tag1 <= tag0;
        ar1  <= ar0;
        ai1  <= ai0;
        br1  <= br0;
        bi1  <= bi0;
        // S2
        p_re <= m_rr - m_ii;
        p_im <= m_ri + m_ir;
        byp2 <= byp1;
        tag2 <= tag1;
        ar2  <= ar1;
        ai2  <= ai1;
        br2  <= br1;
        bi2  <= bi1;
        // S3
        t_re <= byp2 ? {{(Q_W-W_D){br2[W_D-1]}}, br2} : rnd(p_re);
        t_im <= byp2 ? {{(Q_W-W_D){bi2[W_D-1]}}, bi2} : rnd(p_im);
        ar3  <= ar2;
        ai3  <= ai2;
        tag3 <= tag2;
        // S4
        x0_re   <= s_re[W_D-1:0];
        x0_im   <= s_im[W_D-1:0];
        x1_re   <= d_re[W_D-1:0];
        x1_im   <= d_im[W_D-1:0];
        out_tag <= tag3;
    end

endmodule

`default_nettype wire
