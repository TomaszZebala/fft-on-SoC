// write_fsm.v
// AXI-Stream slave (od bloku studenta) -> BRAM_OUT port A, 16-bit/adres probki.
// 12-bit adres => 4096 probek pojemnosci wyniku.
// abort: natychmiastowy powrot do IDLE (np. student nie wygenerowal TLAST).
// stu_tready = 1 zawsze (nie zawieszamy studenta nawet przy overflow).
// Bez zmian wzgledem wersji PYNQ (pamiec->pamiec).

module write_fsm #(
    parameter ADDR_W = 12,
    parameter DEPTH  = (1 << ADDR_W)
)(
    input  wire clk, resetn,
    input  wire start_pulse,
    input  wire abort,              // CTRL[2]: powrot do IDLE, done nie ustawiany
    // od studenta (m_axis)
    input  wire [15:0] stu_tdata,
    input  wire        stu_tvalid,
    output wire        stu_tready,
    input  wire        stu_tlast,
    // status
    output reg               status_done,
    output reg               overflow,
    output reg  [ADDR_W:0]   out_count,      // 0..4096 (o bit szerszy niz adres)
    // port A BRAM_OUT
    output reg  [ADDR_W-1:0] bram_addr_a,
    output reg  [15:0]       bram_din_a,
    output reg               bram_we_a,
    output reg               bram_en_a
);
    localparam S_IDLE=2'd0, S_WRITE=2'd1, S_DONE=2'd2;
    reg [1:0] state;
    reg [ADDR_W:0]   addr;          // o bit szerszy: wykrycie overflow przy DEPTH

    assign stu_tready = 1'b1;

    always @(posedge clk) begin
        if (!resetn) begin
            state<=S_IDLE; addr<=0; status_done<=0; overflow<=0; out_count<=0;
            bram_addr_a<=0; bram_din_a<=0; bram_we_a<=0; bram_en_a<=0;
        end else if (abort) begin
            state<=S_IDLE; bram_we_a<=0; bram_en_a<=0;
        end else begin
            bram_we_a<=0; bram_en_a<=0;
            case (state)
            S_IDLE: begin
                if (start_pulse) begin
                    addr<=0; status_done<=0; overflow<=0; out_count<=0; state<=S_WRITE;
                end
            end
            S_WRITE: begin
                if (stu_tvalid) begin
                    if (addr < DEPTH) begin
                        bram_addr_a<=addr[ADDR_W-1:0]; bram_din_a<=stu_tdata;
                        bram_we_a<=1; bram_en_a<=1;
                        out_count<=addr+1'b1;
                        if (!stu_tlast) addr<=addr+1'b1;
                    end else begin
                        overflow<=1;
                    end
                    if (stu_tlast) state<=S_DONE;
                end
            end
            S_DONE: begin
                status_done<=1;
                state<=S_IDLE;
            end
            default: state<=S_IDLE;
            endcase
        end
    end
endmodule