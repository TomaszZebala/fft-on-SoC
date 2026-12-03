// bram_axil_cap.v
// BRAM_IN dla wersji z XADC/AD2.
//   Port A = AXI-Lite (PS): READ (podglad przechwyconych probek). Write = stub
//            (odpowiada OKAY, nic nie zapisuje) - zrodlem danych jest XADC.
//   Port B = native (PL): READ/WRITE 32-bit, wlasciciel: xadc_capture_reader.
// Pamiec: DEPTH slow x 32-bit, 2 probki 16-bit/slowo (parzysta = [15:0]).
// Tylko 2 adresy (ar_word, addrb) i jeden port zapisu -> czysta inferencja TDP BRAM.
// Jeden clock domain. Latencja portu B: 1 cykl.

`default_nettype none

module bram_axil_cap #(
    parameter integer DEPTH  = 2048,   // slowa 32-bit
    parameter integer ADDR_W = 11      // log2(DEPTH), adres slowa
)(
    // ---- AXI-Lite (PS) ----
    input  wire                     S_AXI_ACLK,
    input  wire                     S_AXI_ARESETN,
    input  wire [ADDR_W+2-1 : 0]    S_AXI_AWADDR,
    input  wire [2 : 0]             S_AXI_AWPROT,
    input  wire                     S_AXI_AWVALID,
    output reg                      S_AXI_AWREADY,
    input  wire [31 : 0]            S_AXI_WDATA,
    input  wire [3 : 0]             S_AXI_WSTRB,
    input  wire                     S_AXI_WVALID,
    output reg                      S_AXI_WREADY,
    output reg  [1 : 0]             S_AXI_BRESP,
    output reg                      S_AXI_BVALID,
    input  wire                     S_AXI_BREADY,
    input  wire [ADDR_W+2-1 : 0]    S_AXI_ARADDR,
    input  wire [2 : 0]             S_AXI_ARPROT,
    input  wire                     S_AXI_ARVALID,
    output reg                      S_AXI_ARREADY,
    output reg  [31 : 0]            S_AXI_RDATA,
    output reg  [1 : 0]             S_AXI_RRESP,
    output reg                      S_AXI_RVALID,
    input  wire                     S_AXI_RREADY,

    // ---- Port B native (PL): R/W ----
    input  wire                     enb,
    input  wire                     web,
    input  wire [ADDR_W-1 : 0]      addrb,
    input  wire [31 : 0]            dinb,
    output reg  [31 : 0]            doutb
);

    (* ram_style = "block" *)
    reg [31:0] mem [0:DEPTH-1];

    // ---- Port B: R/W, read-first, 1 cykl ----
    always @(posedge S_AXI_ACLK) begin
        if (enb) begin
            if (web) mem[addrb] <= dinb;
            doutb <= mem[addrb];
        end
    end

    // ---- AXI-Lite write channel: stub ----
    reg aw_hs, w_hs;
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            S_AXI_AWREADY<=0; S_AXI_WREADY<=0; S_AXI_BVALID<=0; S_AXI_BRESP<=0;
            aw_hs<=0; w_hs<=0;
        end else begin
            if (!S_AXI_AWREADY && S_AXI_AWVALID && !aw_hs) begin S_AXI_AWREADY<=1; aw_hs<=1; end
            else S_AXI_AWREADY<=0;
            if (!S_AXI_WREADY && S_AXI_WVALID && !w_hs) begin S_AXI_WREADY<=1; w_hs<=1; end
            else S_AXI_WREADY<=0;
            if (aw_hs && w_hs && !S_AXI_BVALID) begin
                S_AXI_BVALID<=1; S_AXI_BRESP<=2'b00; aw_hs<=0; w_hs<=0;
            end else if (S_AXI_BVALID && S_AXI_BREADY) begin
                S_AXI_BVALID<=0;
            end
        end
    end

    // ---- AXI-Lite read channel ----
    reg [ADDR_W-1:0] ar_word;
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            S_AXI_ARREADY<=0; ar_word<=0;
        end else begin
            if (!S_AXI_ARREADY && S_AXI_ARVALID) begin
                S_AXI_ARREADY<=1; ar_word<=S_AXI_ARADDR[ADDR_W+1:2];
            end else S_AXI_ARREADY<=0;
        end
    end
    always @(posedge S_AXI_ACLK) begin
        if (!S_AXI_ARESETN) begin
            S_AXI_RVALID<=0; S_AXI_RRESP<=0; S_AXI_RDATA<=0;
        end else begin
            if (S_AXI_ARREADY && S_AXI_ARVALID && !S_AXI_RVALID) begin
                S_AXI_RVALID<=1; S_AXI_RRESP<=0; S_AXI_RDATA<=mem[ar_word];
            end else if (S_AXI_RVALID && S_AXI_RREADY) begin
                S_AXI_RVALID<=0;
            end
        end
    end

endmodule

`default_nettype wire
