// tb_fft_agu.sv
// Test fft_agu + fft_twiddle_rom (polaczone tak jak w fft_v1).
// Porownanie z modelem (agu_N{N}.mem z python/gen_agu_vectors.py): top, bot, k, byp, last, W.
// Dodatkowo, niezaleznie od modelu: bot - top = 2^(s-1), kazdy indeks dokladnie raz na etap,
// N/2 motylkow bez przerw, latencja start -> pierwszy out_valid.

`timescale 1ns/1ps
`default_nettype none

module tb_fft_agu;
    parameter integer LOG2N = 9;
    localparam integer N    = 1 << LOG2N;
    localparam integer NB   = LOG2N - 1;
    localparam integer W_TW = 18;
    localparam integer NV   = LOG2N * N / 2;
    localparam MEMFILE = (LOG2N == 9) ? "twiddle_N512.mem" : "twiddle_N256.mem";
    localparam VECFILE = (LOG2N == 9) ? "agu_N512.mem"     : "agu_N256.mem";

    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    // ======================================================== DUT
    reg                    start = 0;
    reg  [3:0]             stage = 0;
    wire                   a_valid;
    wire                   a_byp;
    wire                   a_last;
    wire [LOG2N-1:0]       a_top;
    wire [LOG2N-1:0]       a_bot;
    wire [NB-1:0]          a_k;
    wire signed [W_TW-1:0] w_re;
    wire signed [W_TW-1:0] w_im;

    fft_agu #(
        .LOG2N(LOG2N)
    ) agu (
        .clk(clk),
        .rst_n(rst_n),
        .start(start),
        .stage(stage),
        .out_valid(a_valid),
        .top(a_top),
        .bot(a_bot),
        .k(a_k),
        .byp(a_byp),
        .out_last(a_last)
    );

    fft_twiddle_rom #(
        .LOG2N(LOG2N),
        .W_TW(W_TW),
        .MEMFILE(MEMFILE)
    ) rom (
        .clk(clk),
        .en(a_valid),
        .k(a_k),
        .w_re(w_re),
        .w_im(w_im)
    );

    // opoznienie wyjsc AGU o latencje ROM (1 takt)
    reg              d_valid = 0;
    reg              d_byp = 0;
    reg              d_last = 0;
    reg [LOG2N-1:0]  d_top = 0;
    reg [LOG2N-1:0]  d_bot = 0;
    reg [NB-1:0]     d_k = 0;
    reg [3:0]        d_stage = 0;
    always @(posedge clk) begin
        d_valid <= a_valid;
        d_byp   <= a_byp;
        d_last  <= a_last;
        d_top   <= a_top;
        d_bot   <= a_bot;
        d_k     <= a_k;
        d_stage <= stage;
    end

    // ======================================================== wektory
    reg [3:0]        e_s    [0:NV-1];
    reg [LOG2N-1:0]  e_top  [0:NV-1];
    reg [LOG2N-1:0]  e_bot  [0:NV-1];
    reg [NB-1:0]     e_k    [0:NV-1];
    reg              e_byp  [0:NV-1];
    reg              e_last [0:NV-1];
    reg [W_TW-1:0]   e_wr   [0:NV-1];
    reg [W_TW-1:0]   e_wi   [0:NV-1];

    // ======================================================== sprawdzanie
    integer idx = 0;
    integer n_err = 0;
    integer in_stage = 0;
    reg     seen [0:N-1];
    integer j;

    task err(input [8*64-1:0] msg);
        begin
            if (n_err < 20)
                $display("ERR #%0d (s=%0d top=%0d): %0s", idx, d_stage, d_top, msg);
            n_err = n_err + 1;
        end
    endtask

    always @(posedge clk) begin
        if (rst_n && d_valid) begin
            if (idx >= NV) begin
                err("nadmiarowy motylek");
            end
            else begin
                if (d_stage !== e_s[idx])
                    err("etap");
                if (d_top !== e_top[idx] || d_bot !== e_bot[idx])
                    err("top/bot");
                if (d_k !== e_k[idx])
                    err("k");
                if (d_byp !== e_byp[idx])
                    err("byp");
                if (d_last !== e_last[idx])
                    err("last");
                if (w_re !== e_wr[idx] || w_im !== e_wi[idx])
                    err("W z ROM");
            end
            // wlasnosci niezalezne od modelu
            if (d_bot - d_top !== (1 << (d_stage - 1)))
                err("bot-top != span");
            if (seen[d_top] || seen[d_bot])
                err("indeks powtorzony w etapie");
            seen[d_top] = 1'b1;
            seen[d_bot] = 1'b1;
            in_stage = in_stage + 1;
            if (d_last) begin
                if (in_stage != N / 2)
                    err("liczba motylkow w etapie");
                for (j = 0; j < N; j = j + 1) begin
                    if (!seen[j])
                        err("indeks pominiety w etapie");
                    seen[j] = 1'b0;
                end
                in_stage = 0;
            end
            idx = idx + 1;
        end
    end

    // ======================================================== pobudzenie (etapy po kolei)
    integer fd;
    integer rc;
    integer n;
    integer s;
    integer lat;
    initial begin
        for (j = 0; j < N; j = j + 1)
            seen[j] = 1'b0;
        fd = $fopen(VECFILE, "r");
        if (fd == 0) begin
            $display("FATAL: brak %0s", VECFILE);
            $finish;
        end
        n = 0;
        while (!$feof(fd) && n < NV) begin
            rc = $fscanf(fd, "%h %h %h %h %h %h %h %h\n", e_s[n], e_top[n], e_bot[n], e_k[n],
                         e_byp[n], e_last[n], e_wr[n], e_wi[n]);
            if (rc == 8)
                n = n + 1;
        end
        $fclose(fd);
        $display("N=%0d: wczytano %0d motylkow (oczekiwano %0d)", N, n, NV);

        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        repeat (2) @(posedge clk);

        for (s = 1; s <= LOG2N; s = s + 1) begin
            @(negedge clk);
            start = 1'b1;
            stage = s;
            @(negedge clk);
            start = 1'b0;
            // latencja do pierwszego out_valid, potem N/2 taktow bez przerwy
            lat = 1;
            while (!a_valid) begin
                @(negedge clk);
                lat = lat + 1;
            end
            if (lat != agu.LATENCY) begin
                $display("ERR latencja etapu %0d: %0d != %0d", s, lat, agu.LATENCY);
                n_err = n_err + 1;
            end
            repeat (N / 2 - 1) begin
                @(negedge clk);
                if (!a_valid) begin
                    $display("ERR przerwa w etapie %0d", s);
                    n_err = n_err + 1;
                end
            end
            @(negedge clk);
            if (a_valid) begin
                $display("ERR motylki po koncu etapu %0d", s);
                n_err = n_err + 1;
            end
            repeat ($urandom % 16) @(negedge clk);   // przerwa miedzy etapami jak w topie
        end
        repeat (5) @(posedge clk);

        if (idx != NV) begin
            $display("ERR: %0d motylkow != %0d", idx, NV);
            n_err = n_err + 1;
        end
        if (n_err == 0)
            $display("PASS: N=%0d, %0d etapow, %0d motylkow (AGU + ROM)", N, LOG2N, idx);
        else
            $display("FAIL: %0d bledow", n_err);
        $finish;
    end
endmodule

`default_nettype wire
