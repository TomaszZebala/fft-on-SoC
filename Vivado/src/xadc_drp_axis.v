// xadc_drp_axis.v
// XADC (Wizard, Interface = DRP) -> AXI-Stream master.
// Wyjscie: int12 rozszerzony znakowo do 16 bit (-2048..2047), 1 LSB = 0.5V/2048.
// Na kazdy eoc_out: odczyt DRP z daddr = {2'b00, channel_out} (VP/VN = 0x03, UG480).
// Odporny na zgubione DRDY (np. kolizja z dostepem JTAG): timeout TO_CYC cykli
// zwalnia rd_busy, wiec adapter nie zawiesza sie na zawsze.
// Diagnostyka (8-bit liczniki zawijane): eoc_cnt, drdy_cnt, to_cnt.
// Jeden clock domain: clk == dclk_in XADC.

`default_nettype none

module xadc_drp_axis #(
    parameter integer TO_CYC = 255
)(
    input  wire        clk,
    input  wire        rst_n,
    // XADC DRP
    input  wire        eoc,
    input  wire [4:0]  channel,
    output reg         den,
    output reg  [6:0]  daddr,
    output wire        dwe,
    output wire [15:0] di,
    input  wire [15:0] drp_do,
    input  wire        drdy,
    // AXI-Stream master
    output reg  [15:0] m_axis_tdata,
    output reg         m_axis_tvalid,
    input  wire        m_axis_tready,
    // diagnostyka
    output reg         dropped,
    output reg         err_evt,         // 1-cykl: timeout DRP lub nadpisana probka
    output wire [31:0] diag            // [7:0]eoc [15:8]drdy [23:16]timeout [24]rd_busy [25]dropped
);
    assign dwe = 1'b0;
    assign di  = 16'h0000;

    reg       rd_busy;
    reg [7:0] to_timer;
    reg [7:0] eoc_cnt, drdy_cnt, to_cnt;

    assign diag = {6'b0, dropped, rd_busy, to_cnt, drdy_cnt, eoc_cnt};

    always @(posedge clk) begin
        if (!rst_n) begin
            den<=0; daddr<=0; rd_busy<=0; to_timer<=0;
            m_axis_tdata<=0; m_axis_tvalid<=0; dropped<=0;
            eoc_cnt<=0; drdy_cnt<=0; to_cnt<=0; err_evt<=0;
        end else begin
            den <= 1'b0;
            err_evt <= 1'b0;
            if (m_axis_tvalid && m_axis_tready) m_axis_tvalid <= 1'b0;

            if (eoc) eoc_cnt <= eoc_cnt + 1'b1;
            if (drdy) drdy_cnt <= drdy_cnt + 1'b1;

            if (rd_busy) begin
                if (drdy) begin
                    rd_busy       <= 1'b0;
                    m_axis_tdata  <= {{4{drp_do[15]}}, drp_do[15:4]};   // int12 -> int16
                    if (m_axis_tvalid && !m_axis_tready) begin dropped <= 1'b1; err_evt <= 1'b1; end
                    m_axis_tvalid <= 1'b1;
                end else if (to_timer == TO_CYC[7:0]) begin
                    rd_busy <= 1'b0;
                    to_cnt  <= to_cnt + 1'b1;
                    err_evt <= 1'b1;
                end else begin
                    to_timer <= to_timer + 1'b1;
                end
            end else if (eoc) begin
                den      <= 1'b1;
                daddr    <= {2'b00, channel};
                rd_busy  <= 1'b1;
                to_timer <= 0;
            end
        end
    end
endmodule

`default_nettype wire