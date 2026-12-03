// fft_loader.v
// AXI-Stream slave -> bufor A. Model: python/fft_model.py, load_frame().
//   - probka int16 saturowana do int12, im = 0
//   - x[n] zapisywane pod adres bitrev(n)
//   - TLAST przed N probkami: ZPAD, reszta adresow wypelniana zerami
//   - N probek bez TLAST: DRAIN, nadmiar odrzucany az do TLAST
// start w dowolnym stanie zaczyna nowa ramke. done: impuls po zapisie ostatniego slowa.

`timescale 1ns/1ps
`default_nettype none

module fft_loader #(
    parameter integer LOG2N = 9,
    parameter integer W_IN  = 12,
    parameter integer W_D   = 24
)(
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 start,
    input  wire [15:0]          s_axis_tdata,
    input  wire                 s_axis_tvalid,
    output wire                 s_axis_tready,
    input  wire                 s_axis_tlast,
    output reg                  ram_we,
    output reg  [LOG2N-1:0]     ram_addr,
    output reg  [2*W_D-1:0]     ram_din,
    output reg                  done
);
    localparam [1:0] L_IDLE = 2'd0,
                     L_LOAD = 2'd1,
                     L_ZPAD = 2'd2,
                     L_DRAIN = 2'd3;
    localparam signed [15:0] MAXV =  (1 <<< (W_IN - 1)) - 1;
    localparam signed [15:0] MINV = -(1 <<< (W_IN - 1));

    reg [1:0]       st;
    reg [LOG2N-1:0] cnt;

    // bitrev(cnt)
    wire [LOG2N-1:0] rev;
    genvar gi;
    generate
        for (gi = 0; gi < LOG2N; gi = gi + 1) begin : g_rev
            assign rev[gi] = cnt[LOG2N-1-gi];
        end
    endgenerate

    // saturacja int16 -> int12, rozszerzenie znaku do W_D
    wire signed [15:0] x_in  = s_axis_tdata;
    wire signed [15:0] x_sat = (x_in > MAXV) ? MAXV : (x_in < MINV) ? MINV : x_in;
    wire [W_D-1:0]     x_re  = {{(W_D-16){x_sat[15]}}, x_sat};

    assign s_axis_tready = (st == L_LOAD) || (st == L_DRAIN);
    wire hs   = s_axis_tvalid && s_axis_tready;
    wire full = &cnt;                                   // cnt == N-1

    always @(posedge clk) begin
        if (!rst_n) begin
            st       <= L_IDLE;
            cnt      <= {LOG2N{1'b0}};
            ram_we   <= 1'b0;
            ram_addr <= {LOG2N{1'b0}};
            ram_din  <= {2*W_D{1'b0}};
            done     <= 1'b0;
        end
        else begin
            ram_we <= 1'b0;
            done   <= 1'b0;
            if (start) begin
                st  <= L_LOAD;
                cnt <= {LOG2N{1'b0}};
            end
            else begin
                case (st)
                    L_LOAD: if (hs) begin
                        ram_we   <= 1'b1;
                        ram_addr <= rev;
                        ram_din  <= {x_re, {W_D{1'b0}}};
                        cnt      <= cnt + 1'b1;
                        if (full) begin
                            if (s_axis_tlast) begin
                                done <= 1'b1;
                                st   <= L_IDLE;
                            end
                            else begin
                                st <= L_DRAIN;
                            end
                        end
                        else if (s_axis_tlast) begin
                            st <= L_ZPAD;
                        end
                    end
                    L_ZPAD: begin
                        ram_we   <= 1'b1;
                        ram_addr <= rev;
                        ram_din  <= {2*W_D{1'b0}};
                        cnt      <= cnt + 1'b1;
                        if (full) begin
                            done <= 1'b1;
                            st   <= L_IDLE;
                        end
                    end
                    L_DRAIN: if (hs && s_axis_tlast) begin
                        done <= 1'b1;
                        st   <= L_IDLE;
                    end
                    default: ;
                endcase
            end
        end
    end

endmodule

`default_nettype wire
