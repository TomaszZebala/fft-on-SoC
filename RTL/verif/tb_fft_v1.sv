// tb_fft_v1.sv
// Test calego bloku fft_v1 przez AXI-Stream, porownanie bit-exact z modelem
// (wektory z python/gen_vectors.py, lista w manifest.txt).
// Dla kazdej ramki: start -> probki wejsciowe (losowe przerwy w tvalid)
// -> 2N slow wyjsciowych (losowy backpressure na tready), sprawdzany tez TLAST.
// Na koncu restart (start) w trakcie LOAD, liczenia i UNLOAD.
// Plusargi: +GAP=<%> przerwy w s_axis_tvalid (20), +RGAP=<%> takty z m_axis_tready = 0 (30).

`timescale 1ns/1ps
`default_nettype none

module tb_fft_v1;
    parameter integer LOG2N = 9;
    localparam integer N = 1 << LOG2N;
    localparam MEMFILE = (LOG2N == 9) ? "twiddle_N512.mem" : "twiddle_N256.mem";
    localparam integer MAXIN  = 1 << 16;
    localparam integer MAXOUT = 1 << 17;
    localparam integer MAXVEC = 32;

    reg clk = 0;
    reg rst_n = 0;
    always #5 clk = ~clk;

    // ======================================================== DUT
    reg         start = 0;
    reg  [15:0] s_tdata = 0;
    reg         s_tvalid = 0;
    reg         s_tlast = 0;
    reg         m_tready = 0;
    wire        s_tready;
    wire        m_tvalid;
    wire        m_tlast;
    wire [15:0] m_tdata;

    fft_v1 #(
        .LOG2N(LOG2N),
        .MEMFILE(MEMFILE)
    ) dut (
        .aclk(clk),
        .aresetn(rst_n),
        .start(start),
        .n_samples(13'd0),
        .s_axis_tdata(s_tdata),
        .s_axis_tvalid(s_tvalid),
        .s_axis_tready(s_tready),
        .s_axis_tlast(s_tlast),
        .m_axis_tdata(m_tdata),
        .m_axis_tvalid(m_tvalid),
        .m_axis_tready(m_tready),
        .m_axis_tlast(m_tlast)
    );

    // ======================================================== wektory
    reg [15:0] vin  [0:MAXIN-1];
    reg [15:0] vout [0:MAXOUT-1];
    string     names [0:MAXVEC-1];
    integer    nins  [0:MAXVEC-1];
    integer    nfrs  [0:MAXVEC-1];
    integer    nvec = 0;
    integer    gap;
    integer    rgap;
    integer    n_err = 0;
    integer    n_frames = 0;

    // wczytanie wektora, rozmiar bierzemy z manifestu
    task automatic load_vec(input string name);
        integer q;
        integer ni;
        integer nf;
        begin
            ni = 0;
            nf = 0;
            for (q = 0; q < nvec; q = q + 1) begin
                if (names[q] == name) begin
                    ni = nins[q];
                    nf = nfrs[q];
                end
            end
            if (nf == 0) begin
                $display("FATAL: brak wektora %0s w manifest.txt", name);
                $finish;
            end
            $readmemh({name, "_in.mem"},  vin,  0, ni * nf - 1);
            $readmemh({name, "_out.mem"}, vout, 0, 2 * N * nf - 1);
        end
    endtask

    task automatic pulse_start;
        begin
            @(negedge clk) start = 1'b1;
            @(negedge clk) start = 1'b0;
            repeat ($urandom % 8) @(negedge clk);
        end
    endtask

    // podanie n probek od vin[base], TLAST na ostatniej jesli with_last
    task automatic drive(input integer base, input integer n, input bit with_last);
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) begin
                @(negedge clk);
                while (($urandom % 100) < gap) begin
                    s_tvalid = 1'b0;
                    @(negedge clk);
                end
                s_tvalid = 1'b1;
                s_tdata  = vin[base + i];
                s_tlast  = with_last && (i == n - 1);
                while (!s_tready)
                    @(negedge clk);
            end
            @(negedge clk);
            s_tvalid = 1'b0;
            s_tlast  = 1'b0;
        end
    endtask

    // odbior 2N slow i porownanie z vout[base..]
    task automatic collect(input string name, input integer fr, input integer base);
        integer j;
        integer errs;
        begin
            j = 0;
            errs = 0;
            while (j < 2 * N) begin
                @(negedge clk);
                m_tready = (($urandom % 100) >= rgap);
                if (m_tvalid && m_tready) begin
                    if (m_tdata !== vout[base + j] || m_tlast !== (j == 2 * N - 1)) begin
                        if (errs < 5)
                            $display("ERR %0s[%0d] slowo %0d (bin %0d %0s): %h last=%b, oczek. %h last=%b",
                                     name, fr, j, j / 2, (j % 2) ? "im" : "re", m_tdata, m_tlast,
                                     vout[base + j], (j == 2 * N - 1));
                        errs = errs + 1;
                    end
                    j = j + 1;
                end
            end
            // po TLAST nic wiecej nie powinno wyjsc
            @(negedge clk) m_tready = 1'b1;
            repeat (16) begin
                @(negedge clk);
                if (m_tvalid) begin
                    $display("ERR %0s[%0d]: slowo po TLAST", name, fr);
                    errs = errs + 1;
                end
            end
            m_tready = 1'b0;
            n_err = n_err + errs;
        end
    endtask

    task automatic run_frame(input string name, input integer fr, input integer nin);
        begin
            pulse_start;
            fork
                drive(fr * nin, nin, 1'b1);
                collect(name, fr, fr * 2 * N);
            join
            n_frames = n_frames + 1;
        end
    endtask

    // timeout, gdyby DUT sie zawiesil
    initial begin
        #200_000_000;
        $display("FAIL: timeout, ramek %0d, bledow %0d", n_frames, n_err);
        $finish;
    end

    // ======================================================== main
    integer fd;
    integer rc;
    integer v;
    integer fr;
    integer e0;
    integer a;
    integer b;
    string  nm;
    initial begin
        if (!$value$plusargs("GAP=%d", gap))
            gap = 20;
        if (!$value$plusargs("RGAP=%d", rgap))
            rgap = 30;

        fd = $fopen("manifest.txt", "r");
        if (fd == 0) begin
            $display("FATAL: brak manifest.txt");
            $finish;
        end
        while (!$feof(fd) && nvec < MAXVEC) begin
            rc = $fscanf(fd, "%s %d %d\n", nm, a, b);
            if (rc == 3) begin
                names[nvec] = nm;
                nins[nvec]  = a;
                nfrs[nvec]  = b;
                nvec = nvec + 1;
            end
        end
        $fclose(fd);
        $display("N=%0d: %0d wektorow, GAP=%0d%%, RGAP=%0d%%", N, nvec, gap, rgap);

        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (4) @(posedge clk);

        // ramki z manifestu
        for (v = 0; v < nvec; v = v + 1) begin
            load_vec(names[v]);
            e0 = n_err;
            for (fr = 0; fr < nfrs[v]; fr = fr + 1)
                run_frame(names[v], fr, nins[v]);
            $display("  %-10s %3d ramek  %0s", names[v], nfrs[v], (n_err == e0) ? "OK" : "FAIL");
        end

        // restart w trakcie LOAD: 200 probek bez TLAST, potem pelna ramka
        load_vec("noise");
        pulse_start;
        drive(0, 200, 1'b0);
        load_vec("tones3");
        e0 = n_err;
        run_frame("restart_load", 0, N);
        $display("  %-10s           %0s", "rst@LOAD", (n_err == e0) ? "OK" : "FAIL");

        // restart w trakcie liczenia etapow
        load_vec("impulse1");
        pulse_start;
        drive(0, N, 1'b1);
        repeat (N) @(negedge clk);
        load_vec("tone26");
        e0 = n_err;
        run_frame("restart_comp", 0, N);
        $display("  %-10s           %0s", "rst@COMP", (n_err == e0) ? "OK" : "FAIL");

        // restart w trakcie UNLOAD (m_tready = 0, wyjscie stoi)
        load_vec("dc_full");
        pulse_start;
        drive(0, N, 1'b1);
        repeat (12 * N) @(negedge clk);
        if (!m_tvalid) begin
            $display("ERR: UNLOAD nie osiagniety");
            n_err = n_err + 1;
        end
        load_vec("nyquist");
        e0 = n_err;
        run_frame("restart_unl", 0, N);
        $display("  %-10s           %0s", "rst@UNL", (n_err == e0) ? "OK" : "FAIL");

        if (n_err == 0)
            $display("PASS: N=%0d, %0d ramek bit-exact (+3 restarty)", N, n_frames - 3);
        else
            $display("FAIL: %0d bledow", n_err);
        $finish;
    end
endmodule

`default_nettype wire
