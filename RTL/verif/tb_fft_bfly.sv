// tb_fft_bfly.sv
// Test samego motylka, porownanie z modelem (wektory z python/gen_bfly_vectors.py).
// Sprawdza wynik x0/x1 co do bitu, kolejnosc (przez tag) i stala latencje,
// przy losowych przerwach w in_valid.
// Plusargi: +VEC=<plik> (bfly_vectors.mem), +GAP=<%> takty bez in_valid (25).

`timescale 1ns/1ps
`default_nettype none

module tb_fft_bfly;
    localparam integer W_D   = 24;
    localparam integer W_TW  = 18;
    localparam integer TAG_W = 16;
    localparam integer MAXV  = 32768;

    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    // ======================================================== wektory
    reg [W_D-1:0]  v_ar  [0:MAXV-1];
    reg [W_D-1:0]  v_ai  [0:MAXV-1];
    reg [W_D-1:0]  v_br  [0:MAXV-1];
    reg [W_D-1:0]  v_bi  [0:MAXV-1];
    reg [W_TW-1:0] v_wr  [0:MAXV-1];
    reg [W_TW-1:0] v_wi  [0:MAXV-1];
    reg            v_byp [0:MAXV-1];
    reg [W_D-1:0]  e0r   [0:MAXV-1];
    reg [W_D-1:0]  e0i   [0:MAXV-1];
    reg [W_D-1:0]  e1r   [0:MAXV-1];
    reg [W_D-1:0]  e1i   [0:MAXV-1];
    integer        issue_cyc [0:MAXV-1];
    integer        nvec;
    integer        fd;
    integer        rc;

    // ======================================================== DUT
    reg                    in_valid = 0;
    reg                    in_byp = 0;
    reg  signed [W_D-1:0]  a_re = 0;
    reg  signed [W_D-1:0]  a_im = 0;
    reg  signed [W_D-1:0]  b_re = 0;
    reg  signed [W_D-1:0]  b_im = 0;
    reg  signed [W_TW-1:0] w_re = 0;
    reg  signed [W_TW-1:0] w_im = 0;
    reg  [TAG_W-1:0]       in_tag = 0;
    wire                   out_valid;
    wire signed [W_D-1:0]  x0_re;
    wire signed [W_D-1:0]  x0_im;
    wire signed [W_D-1:0]  x1_re;
    wire signed [W_D-1:0]  x1_im;
    wire [TAG_W-1:0]       out_tag;

    fft_bfly #(
        .W_D(W_D),
        .W_TW(W_TW),
        .TAG_W(TAG_W)
    ) dut (
        .clk(clk),
        .rst_n(rst_n),
        .in_valid(in_valid),
        .in_byp(in_byp),
        .a_re(a_re),
        .a_im(a_im),
        .b_re(b_re),
        .b_im(b_im),
        .w_re(w_re),
        .w_im(w_im),
        .in_tag(in_tag),
        .out_valid(out_valid),
        .x0_re(x0_re),
        .x0_im(x0_im),
        .x1_re(x1_re),
        .x1_im(x1_im),
        .out_tag(out_tag)
    );

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ======================================================== sprawdzanie wyjscia
    integer n_out = 0;
    integer n_err = 0;
    always @(posedge clk) begin
        if (rst_n && out_valid) begin
            if (out_tag !== n_out[TAG_W-1:0]) begin
                $display("ERR kolejnosc: tag=%0d oczekiwano %0d", out_tag, n_out);
                n_err = n_err + 1;
            end
            else begin
                if (cyc - issue_cyc[n_out] != dut.LATENCY) begin
                    $display("ERR latencja #%0d: %0d != %0d", n_out, cyc - issue_cyc[n_out], dut.LATENCY);
                    n_err = n_err + 1;
                end
                if (x0_re !== e0r[n_out] || x0_im !== e0i[n_out] ||
                    x1_re !== e1r[n_out] || x1_im !== e1i[n_out]) begin
                    if (n_err < 20)
                        $display("ERR #%0d: x0=(%h,%h) x1=(%h,%h) oczek. x0=(%h,%h) x1=(%h,%h)",
                                 n_out, x0_re, x0_im, x1_re, x1_im,
                                 e0r[n_out], e0i[n_out], e1r[n_out], e1i[n_out]);
                    n_err = n_err + 1;
                end
            end
            n_out = n_out + 1;
        end
    end

    // ======================================================== pobudzenie
    reg [1023:0] vecfile;
    integer      gap;
    integer      i;
    initial begin
        if (!$value$plusargs("VEC=%s", vecfile))
            vecfile = "bfly_vectors.mem";
        if (!$value$plusargs("GAP=%d", gap))
            gap = 25;

        fd = $fopen(vecfile, "r");
        if (fd == 0) begin
            $display("FATAL: brak pliku %0s", vecfile);
            $finish;
        end
        nvec = 0;
        while (!$feof(fd) && nvec < MAXV) begin
            rc = $fscanf(fd, "%h %h %h %h %h %h %h %h %h %h %h\n",
                         v_ar[nvec], v_ai[nvec], v_br[nvec], v_bi[nvec],
                         v_wr[nvec], v_wi[nvec], v_byp[nvec],
                         e0r[nvec], e0i[nvec], e1r[nvec], e1i[nvec]);
            if (rc == 11)
                nvec = nvec + 1;
        end
        $fclose(fd);
        $display("Wczytano %0d wektorow, GAP=%0d%%, LATENCY=%0d", nvec, gap, dut.LATENCY);

        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        @(posedge clk);

        i = 0;
        while (i < nvec) begin
            @(negedge clk);
            if (($urandom % 100) < gap) begin
                in_valid = 1'b0;
            end
            else begin
                in_valid = 1'b1;
                a_re     = v_ar[i];
                a_im     = v_ai[i];
                b_re     = v_br[i];
                b_im     = v_bi[i];
                w_re     = v_wr[i];
                w_im     = v_wi[i];
                in_byp   = v_byp[i];
                in_tag   = i[TAG_W-1:0];
                issue_cyc[i] = cyc;
                i = i + 1;
            end
        end
        @(negedge clk) in_valid = 1'b0;

        repeat (dut.LATENCY + 5) @(posedge clk);
        if (n_out != nvec) begin
            $display("ERR: wyjsc %0d != wejsc %0d", n_out, nvec);
            n_err = n_err + 1;
        end
        if (n_err == 0)
            $display("PASS: %0d motylkow bit-exact", nvec);
        else
            $display("FAIL: %0d bledow", n_err);
        $finish;
    end
endmodule

`default_nettype wire
