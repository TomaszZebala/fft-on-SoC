// fft_unloader.v
// Bufor wynikowy -> AXI-Stream master. Model: python/fft_model.py, pack_output().
//   y = sat16(round_conv(X, SHIFT)), kolejnosc naturalna, re przed im, TLAST na im[N-1].
// 2 takty na bin przy tready = 1. Odczyt kolejnego binu idzie przy handshake im,
// a RAM trzyma dout przy en = 0, wiec backpressure nie wymaga dodatkowego bufora.
// abort: natychmiast do IDLE (tvalid = 0).

`timescale 1ns/1ps
`default_nettype none

module fft_unloader #(
    parameter integer LOG2N = 9,
    parameter integer W_D   = 24,
    parameter integer SHIFT = 4
)(
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 start,
    input  wire                 abort,
    output wire                 ram_en,
    output wire [LOG2N-1:0]     ram_addr,
    input  wire [2*W_D-1:0]     ram_dout,
    output wire [15:0]          m_axis_tdata,
    output wire                 m_axis_tvalid,
    input  wire                 m_axis_tready,
    output wire                 m_axis_tlast,
    output reg                  done
);
    localparam [2:0] U_IDLE = 3'd0,
                     U_RD0  = 3'd1,
                     U_CAP  = 3'd2,
                     U_RE   = 3'd3,
                     U_IM   = 3'd4;

    reg [2:0]       st;
    reg [LOG2N-1:0] idx;                     // bin aktualnie wysylany
    reg [15:0]      y_re;
    reg [15:0]      y_im;

    // round_conv(x, SHIFT) + saturacja do int16
    localparam integer HALF = (SHIFT > 0) ? (1 << (SHIFT - 1)) : 0;
    localparam integer MASK = (1 << SHIFT) - 1;

    function [15:0] conv;
        input signed [W_D-1:0] x;
        reg   signed [W_D:0]   q;
        integer                r;
        begin
            q = x;
            if (SHIFT > 0) begin
                q = x >>> SHIFT;
                r = x & MASK;
                if ((r > HALF) || ((r == HALF) && q[0]))
                    q = q + 1;
            end
            if (q > 32767)
                conv = 16'h7FFF;
            else if (q < -32768)
                conv = 16'h8000;
            else
                conv = q[15:0];
        end
    endfunction

    wire [15:0] c_re = conv(ram_dout[2*W_D-1:W_D]);
    wire [15:0] c_im = conv(ram_dout[W_D-1:0]);

    assign m_axis_tvalid = (st == U_RE) || (st == U_IM);
    assign m_axis_tdata  = (st == U_IM) ? y_im : y_re;
    wire   last_bin      = &idx;
    assign m_axis_tlast  = (st == U_IM) && last_bin;
    wire   hs            = m_axis_tvalid && m_axis_tready;
    wire   next_bin      = (st == U_IM) && hs && !last_bin;

    // bin 0 czytany w U_RD0, bin 1 w U_CAP, dalej bin idx+2 przy przejsciu na kolejny bin
    assign ram_en   = (st == U_RD0) || (st == U_CAP) || next_bin;
    assign ram_addr = (st == U_RD0) ? {LOG2N{1'b0}} :
                      (st == U_CAP) ? {{(LOG2N-1){1'b0}}, 1'b1} : idx + 2'd2;

    always @(posedge clk) begin
        if (!rst_n) begin
            st   <= U_IDLE;
            idx  <= {LOG2N{1'b0}};
            y_re <= 16'd0;
            y_im <= 16'd0;
            done <= 1'b0;
        end
        else begin
            done <= 1'b0;
            if (abort) begin
                st <= U_IDLE;
            end
            else if (start) begin
                idx <= {LOG2N{1'b0}};
                st  <= U_RD0;
            end
            else begin
                case (st)
                    U_RD0: st <= U_CAP;
                    U_CAP: begin                      // bin 0
                        y_re <= c_re;
                        y_im <= c_im;
                        st   <= U_RE;
                    end
                    U_RE: if (hs) st <= U_IM;
                    U_IM: if (hs) begin
                        if (last_bin) begin
                            st   <= U_IDLE;
                            done <= 1'b1;
                        end
                        else begin                    // bin idx+1
                            y_re <= c_re;
                            y_im <= c_im;
                            idx  <= idx + 1'b1;
                            st   <= U_RE;
                        end
                    end
                    default: ;
                endcase
            end
        end
    end

endmodule

`default_nettype wire
