// xadc_capture_reader.v
// Faza 1 (CAPTURE): XADC M_AXIS -> BRAM_IN port B. Pakowanie 2 probki/slowo:
//   probka parzysta -> [15:0], nieparzysta -> [31:16]. Zapis slowa po probce
//   nieparzystej (lub po ostatniej, gdy COUNT nieparzysty: gorna polowka = 0).
// Faza 2 (REPLAY): BRAM_IN port B -> AXIS master do bloku studenta.
//   Logika 1:1 z bram_axis_reader (wariant A), TLAST na probce COUNT-1.
//
// s_axis_tready = 1 zawsze: FIFO XADC jest stale oprozniane, wiec okno zaczyna
// sie od swiezej probki po START (brak starych probek z FIFO / dziury w czasie).
// Probki spoza S_CAP sa odrzucane.
//
// COUNT przycinany do 2*DEPTH (4096). COUNT=0 -> START ignorowany.
// cap_err: blad zrodla (timeout DRP / nadpisana probka) w trakcie S_CAP = brak probki,
//          czyli nieciaglosc w oknie. Kasowany przy START.
// abort (CTRL[2]): kazdy stan -> IDLE (zawieszony blok studenta / brak TLAST).
// stu_start/stu_n: impuls nowej ramki i N dla bloku studenta.
// test_mode (CTRL[1]): zrodlo = licznik 0,1,2,... - test lancucha bez XADC.
// Jeden clock domain. RD_LAT = latencja portu B (bram_axil_cap: 1).

`default_nettype none

module xadc_capture_reader #(
    parameter integer ADDR_W  = 11,   // adres slowa: 2048 slow = 4096 probek
    parameter integer COUNT_W = 25,
    parameter integer RD_LAT  = 1
)(
    input  wire                 clk,
    input  wire                 rst_n,
    input  wire                 start,
    input  wire                 abort,       // CTRL[2]: natychmiastowy powrot do IDLE
    input  wire [COUNT_W-1:0]   count,
    input  wire                 test_mode,   // 1: zrodlo = licznik 0,1,2,... zamiast XADC
    input  wire                 src_err,     // <- xadc_drp_axis.err_evt
    // XADC AXIS slave
    input  wire [15:0]          s_axis_tdata,
    input  wire                 s_axis_tvalid,
    output wire                 s_axis_tready,
    // BRAM_IN port B (native, 32-bit, R/W)
    output reg                  enb,
    output reg                  web,
    output reg  [ADDR_W-1:0]    addrb,
    output reg  [31:0]          dinb,
    input  wire [31:0]          doutb,
    // AXIS master -> student
    output reg  [15:0]          m_axis_tdata,
    output reg                  m_axis_tvalid,
    output reg                  m_axis_tlast,
    input  wire                 m_axis_tready,
    output reg                  busy,
    output reg                  cap_err,     // luka w danych w tym capture (lepka do START)
    // do bloku studenta
    output reg                  stu_start,   // impuls: nowa ramka (rownoczesnie z waznym stu_n)
    output wire [12:0]          stu_n        // N tej ramki (po przycieciu), stabilne do kolejnego START
);

    localparam [COUNT_W-1:0] MAXS = (1 << (ADDR_W+1));

    localparam [2:0] S_IDLE = 3'd0,
                     S_CAP  = 3'd1,
                     S_RST  = 3'd2,   // start odczytu slowa 0
                     S_LOAD = 3'd3,
                     S_LOW  = 3'd4,
                     S_HIGH = 3'd5,
                     S_DONE = 3'd6;

    reg [2:0]          state;
    reg [COUNT_W-1:0]  n;
    reg [COUNT_W-1:0]  sample_idx;
    reg [ADDR_W-1:0]   word_addr;
    reg [15:0]         lo_reg;
    reg [31:0]         word_reg;
    reg [1:0]          lat_cnt;

    assign s_axis_tready = 1'b1;
    assign stu_n = n[12:0];

    // ---- wybor zrodla: XADC albo licznik testowy ----
    reg  [15:0] tcnt;
    reg         tmode;                       // test_mode zatrzasniety przy START
    wire        src_valid = tmode ? 1'b1 : s_axis_tvalid;
    wire [15:0] src_data  = tmode ? tcnt : s_axis_tdata;

    wire [COUNT_W-1:0] n_clamp = (count > MAXS) ? MAXS : count;
    wire is_last      = (sample_idx == (n - 1'b1));
    wire next_is_last = ((sample_idx + 1'b1) == (n - 1'b1));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state<=S_IDLE; n<=0; sample_idx<=0; word_addr<=0; lo_reg<=0;
            word_reg<=0; lat_cnt<=0; tcnt<=0; tmode<=0;
            enb<=0; web<=0; addrb<=0; dinb<=0;
            m_axis_tdata<=0; m_axis_tvalid<=0; m_axis_tlast<=0; busy<=0; cap_err<=0; stu_start<=0;
        end else begin
            enb <= 1'b0;
            web <= 1'b0;
            stu_start <= 1'b0;
            if (abort) begin
                state<=S_IDLE; busy<=1'b0;
                m_axis_tvalid<=1'b0; m_axis_tlast<=1'b0;
            end else
            case (state)

            // ---------------- IDLE ----------------
            S_IDLE: begin
                m_axis_tvalid<=1'b0; m_axis_tlast<=1'b0; busy<=1'b0;
                if (start && (count != {COUNT_W{1'b0}})) begin
                    n<=n_clamp; sample_idx<=0; word_addr<=0;
                    tmode<=test_mode; tcnt<=0; cap_err<=1'b0; stu_start<=1'b1;
                    busy<=1'b1; state<=S_CAP;
                end
            end

            // ---------------- CAPTURE ----------------
            S_CAP: begin
                if (src_err && !tmode) cap_err <= 1'b1;
                if (src_valid) begin
                    tcnt <= tcnt + 1'b1;
                    if (!sample_idx[0]) begin
                        lo_reg <= src_data;
                        if (is_last) begin          // COUNT nieparzysty
                            enb<=1'b1; web<=1'b1; addrb<=word_addr;
                            dinb<={16'h0000, src_data};
                            state<=S_RST;
                        end
                    end else begin
                        enb<=1'b1; web<=1'b1; addrb<=word_addr;
                        dinb<={src_data, lo_reg};
                        word_addr<=word_addr+1'b1;
                        if (is_last) state<=S_RST;
                    end
                    sample_idx<=sample_idx+1'b1;
                end
            end

            // ---------------- REPLAY: odczyt slowa 0 ----------------
            // Zapis ostatniego slowa trafia do pamieci na tym zboczu,
            // odczyt slowa 0 na nastepnym -> brak kolizji.
            S_RST: begin
                sample_idx<=0; word_addr<=0;
                addrb<=0; enb<=1'b1;
                lat_cnt<=RD_LAT[1:0];
                state<=S_LOAD;
            end

            S_LOAD: begin
                m_axis_tvalid<=1'b0;
                if (lat_cnt == 2'd0) begin
                    word_reg<=doutb;
                    m_axis_tdata<=doutb[15:0];
                    m_axis_tvalid<=1'b1;
                    m_axis_tlast<=is_last;
                    state<=S_LOW;
                end else begin
                    lat_cnt<=lat_cnt-1'b1;
                end
            end

            S_LOW: begin
                if (m_axis_tvalid && m_axis_tready) begin
                    if (is_last) begin
                        m_axis_tvalid<=1'b0; m_axis_tlast<=1'b0; state<=S_DONE;
                    end else begin
                        sample_idx<=sample_idx+1'b1;
                        m_axis_tdata<=word_reg[31:16];
                        m_axis_tvalid<=1'b1;
                        m_axis_tlast<=next_is_last;
                        state<=S_HIGH;
                    end
                end
            end

            S_HIGH: begin
                if (m_axis_tvalid && m_axis_tready) begin
                    if (m_axis_tlast) begin
                        m_axis_tvalid<=1'b0; m_axis_tlast<=1'b0; state<=S_DONE;
                    end else begin
                        sample_idx<=sample_idx+1'b1;
                        word_addr<=word_addr+1'b1;
                        addrb<=word_addr+1'b1;
                        enb<=1'b1;
                        lat_cnt<=RD_LAT[1:0];
                        m_axis_tvalid<=1'b0;
                        state<=S_LOAD;
                    end
                end
            end

            S_DONE: begin
                m_axis_tvalid<=1'b0; m_axis_tlast<=1'b0; busy<=1'b0; state<=S_IDLE;
            end

            default: state<=S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire