// fft_v1.v
// Top FFT: radix-2 DIT, iteracyjne, jeden motylek, bufory ping-pong A/B.
// Model: python/fft_model.py, fft_fixed().
//
// FSM: IDLE -> LOAD -> STAGE (s = 1..LOG2N) -> UNLOAD -> IDLE
//   etapy nieparzyste czytaja A i pisza B, parzyste odwrotnie,
//   wynik jest w B dla nieparzystego LOG2N, w A dla parzystego.
// Etap konczy sie, gdy z motylka wyjdzie ostatni wynik (tag last).
// start w dowolnym stanie zaczyna nowa ramke. n_samples nieuzywane (ramka = N probek + TLAST).

`timescale 1ns/1ps
`default_nettype none

module fft_v1 #(
    parameter integer LOG2N   = 9,
    parameter integer W_IN    = 12,
    parameter integer W_D     = 24,
    parameter integer W_TW    = 18,
    parameter integer SHIFT   = 4,
    parameter         MEMFILE = "twiddle_N512.mem"
)(
    input  wire         aclk,
    input  wire         aresetn,
    input  wire         start,
    input  wire [12:0]  n_samples,
    input  wire [15:0]  s_axis_tdata,
    input  wire         s_axis_tvalid,
    output wire         s_axis_tready,
    input  wire         s_axis_tlast,
    output wire [15:0]  m_axis_tdata,
    output wire         m_axis_tvalid,
    input  wire         m_axis_tready,
    output wire         m_axis_tlast
);
    localparam integer NB      = LOG2N - 1;
    localparam integer DW      = 2 * W_D;       // {re, im}
    localparam integer TAG_W   = 2 * LOG2N + 1; // {last, top, bot}
    localparam         FINAL_B = LOG2N % 2;     // wynik w B dla nieparzystej liczby etapow

    wire clk = aclk;
    wire rst_n = aresetn;

    // ======================================================== FSM
    localparam [1:0] C_IDLE = 2'd0,
                     C_LOAD = 2'd1,
                     C_STAGE = 2'd2,
                     C_UNLOAD = 2'd3;
    reg [1:0] cst;
    reg [3:0] stage;
    reg       src_b; // 0: czytaj A pisz B, 1: czytaj B pisz A
    reg       agu_start;
    reg       unl_start;

    wire ld_done;
    wire unl_done;
    wire bf_valid;
    wire wr_last;
    wire stage_done = (cst == C_STAGE) && bf_valid && wr_last;

    always @(posedge clk) begin
        if (!rst_n) begin
            cst       <= C_IDLE;
            stage     <= 4'd0;
            src_b     <= 1'b0;
            agu_start <= 1'b0;
            unl_start <= 1'b0;
        end
        else begin
            agu_start <= 1'b0;
            unl_start <= 1'b0;
            if (start) begin
                cst <= C_LOAD;
            end
            else begin
                case (cst)
                    C_LOAD: if (ld_done) begin
                        cst       <= C_STAGE;
                        stage     <= 4'd1;
                        src_b     <= 1'b0;
                        agu_start <= 1'b1;
                    end
                    C_STAGE: if (stage_done) begin
                        if (stage == LOG2N[3:0]) begin
                            cst       <= C_UNLOAD;
                            unl_start <= 1'b1;
                        end
                        else begin
                            stage     <= stage + 1'b1;
                            src_b     <= ~src_b;
                            agu_start <= 1'b1;
                        end
                    end
                    C_UNLOAD: if (unl_done) cst <= C_IDLE;
                    default: ;
                endcase
            end
        end
    end

    // ======================================================== loader
    wire             ld_we;
    wire [LOG2N-1:0] ld_addr;
    wire [DW-1:0]    ld_din;

    fft_loader #(
        .LOG2N(LOG2N),
        .W_IN(W_IN),
        .W_D(W_D)
    ) u_loader (
        .clk(clk),
        .rst_n(rst_n),
        .start(start),
        .s_axis_tdata(s_axis_tdata),
        .s_axis_tvalid(s_axis_tvalid),
        .s_axis_tready(s_axis_tready),
        .s_axis_tlast(s_axis_tlast),
        .ram_we(ld_we),
        .ram_addr(ld_addr),
        .ram_din(ld_din),
        .done(ld_done)
    );

    // ======================================================== AGU + ROM
    wire             ag_valid;
    wire             ag_byp;
    wire             ag_last;
    wire [LOG2N-1:0] ag_top;
    wire [LOG2N-1:0] ag_bot;
    wire [NB-1:0]    ag_k;

    fft_agu #(
        .LOG2N(LOG2N)
    ) u_agu (
        .clk(clk),
        .rst_n(rst_n),
        .start(agu_start),
        .stage(stage),
        .out_valid(ag_valid),
        .top(ag_top),
        .bot(ag_bot),
        .k(ag_k),
        .byp(ag_byp),
        .out_last(ag_last)
    );

    wire signed [W_TW-1:0] w_re;
    wire signed [W_TW-1:0] w_im;

    fft_twiddle_rom #(
        .LOG2N(LOG2N),
        .W_TW(W_TW),
        .MEMFILE(MEMFILE)
    ) u_rom (
        .clk(clk),
        .en(ag_valid),
        .k(ag_k),
        .w_re(w_re),
        .w_im(w_im)
    );

    // opoznienie sterowania o 1 takt (latencja RAM/ROM)
    reg              rd_valid;
    reg              rd_byp;
    reg              rd_last;
    reg [LOG2N-1:0]  rd_top;
    reg [LOG2N-1:0]  rd_bot;
    always @(posedge clk) begin
        if (!rst_n) begin
            rd_valid <= 1'b0;
        end
        else begin
            rd_valid <= ag_valid && (cst == C_STAGE);
        end
        rd_byp  <= ag_byp;
        rd_last <= ag_last;
        rd_top  <= ag_top;
        rd_bot  <= ag_bot;
    end

    // ======================================================== bufory A / B
    wire [DW-1:0]    a_dout1;
    wire [DW-1:0]    a_dout2;
    wire [DW-1:0]    b_dout1;
    wire [DW-1:0]    b_dout2;
    wire [DW-1:0]    x0;
    wire [DW-1:0]    x1;
    wire [LOG2N-1:0] wr_top;
    wire [LOG2N-1:0] wr_bot;
    wire             wr_en = bf_valid && (cst == C_STAGE);
    wire             unl_en;
    wire [LOG2N-1:0] unl_addr;

    wire stg  = (cst == C_STAGE);
    wire rd_a = stg && !src_b;
    wire rd_b = stg && src_b;  // bufor zrodlowy etapu
    wire wr_a = stg && src_b;
    wire wr_b = stg && !src_b; // bufor docelowy etapu
    wire ld   = (cst == C_LOAD);
    wire un_a = (cst == C_UNLOAD) && !FINAL_B;
    wire un_b = (cst == C_UNLOAD) && FINAL_B;

    // port 1: top / loader / unloader, port 2: bot
    fft_ram_tdp #(
        .AW(LOG2N),
        .DW(DW)
    ) u_buf_a (
        .clk(clk),
        .en1  (ld ? ld_we : rd_a ? ag_valid : wr_a ? wr_en : un_a ? unl_en : 1'b0),
        .we1  (ld ? ld_we : wr_a ? wr_en : 1'b0),
        .addr1(ld ? ld_addr : rd_a ? ag_top : wr_a ? wr_top : unl_addr),
        .din1 (ld ? ld_din : x0),
        .dout1(a_dout1),
        .en2  (rd_a ? ag_valid : wr_a ? wr_en : 1'b0),
        .we2  (wr_a ? wr_en : 1'b0),
        .addr2(rd_a ? ag_bot : wr_bot),
        .din2 (x1),
        .dout2(a_dout2)
    );

    fft_ram_tdp #(
        .AW(LOG2N),
        .DW(DW)
    ) u_buf_b (
        .clk(clk),
        .en1  (rd_b ? ag_valid : wr_b ? wr_en : un_b ? unl_en : 1'b0),
        .we1  (wr_b ? wr_en : 1'b0),
        .addr1(rd_b ? ag_top : wr_b ? wr_top : unl_addr),
        .din1 (x0),
        .dout1(b_dout1),
        .en2  (rd_b ? ag_valid : wr_b ? wr_en : 1'b0),
        .we2  (wr_b ? wr_en : 1'b0),
        .addr2(rd_b ? ag_bot : wr_bot),
        .din2 (x1),
        .dout2(b_dout2)
    );

    // ======================================================== motylek
    wire [DW-1:0]         op_a = src_b ? b_dout1 : a_dout1;
    wire [DW-1:0]         op_b = src_b ? b_dout2 : a_dout2;
    wire signed [W_D-1:0] x0_re;
    wire signed [W_D-1:0] x0_im;
    wire signed [W_D-1:0] x1_re;
    wire signed [W_D-1:0] x1_im;
    wire [TAG_W-1:0]      bf_tag;

    fft_bfly #(
        .W_D(W_D),
        .W_TW(W_TW),
        .TAG_W(TAG_W)
    ) u_bfly (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(rd_valid),
        .in_byp(rd_byp),
        .a_re(op_a[DW-1:W_D]),
        .a_im(op_a[W_D-1:0]),
        .b_re(op_b[DW-1:W_D]),
        .b_im(op_b[W_D-1:0]),
        .w_re(w_re),
        .w_im(w_im),
        .in_tag({rd_last, rd_top, rd_bot}),
        .out_valid(bf_valid),
        .x0_re(x0_re),
        .x0_im(x0_im),
        .x1_re(x1_re),
        .x1_im(x1_im),
        .out_tag(bf_tag)
    );

    assign {wr_last, wr_top, wr_bot} = bf_tag;
    assign x0 = {x0_re, x0_im};
    assign x1 = {x1_re, x1_im};

    // ======================================================== unloader
    fft_unloader #(
        .LOG2N(LOG2N),
        .W_D(W_D),
        .SHIFT(SHIFT)
    ) u_unloader (
        .clk(clk),
        .rst_n(rst_n),
        .start(unl_start),
        .abort(start),
        .ram_en(unl_en),
        .ram_addr(unl_addr),
        .ram_dout(FINAL_B ? b_dout1 : a_dout1),
        .m_axis_tdata(m_axis_tdata),
        .m_axis_tvalid(m_axis_tvalid),
        .m_axis_tready(m_axis_tready),
        .m_axis_tlast(m_axis_tlast),
        .done(unl_done)
    );

endmodule

`default_nettype wire
