`timescale 1ns/1ps
module tb;
  reg clk=0, rst_n=0; always #5 clk=~clk;
  reg start=0; reg [24:0] count=0;
  // XADC model: tvalid 1 cykl co PER cykli, dane rosnace
  reg [15:0] xd=16'h1000; reg xv=0; integer pc=0; localparam PER=7;
  wire xr;
  always @(posedge clk) begin
    pc <= (pc==PER-1)?0:pc+1;
    if (xv && xr) begin xv<=0; xd<=xd+16'h0010; end
    else if (pc==0) xv<=1;
  end
  wire enb,web; wire [10:0] addrb; wire [31:0] dinb, doutb;
  wire [15:0] s_d; wire s_v, s_l, s_r;
  wire busy;
  xadc_capture_reader dut(.clk(clk),.rst_n(rst_n),.start(start),.count(count),
    .s_axis_tdata(xd),.s_axis_tvalid(xv),.s_axis_tready(xr),
    .enb(enb),.web(web),.addrb(addrb),.dinb(dinb),.doutb(doutb),
    .m_axis_tdata(s_d),.m_axis_tvalid(s_v),.m_axis_tlast(s_l),.m_axis_tready(s_r),.busy(busy));
  bram_axil_cap bin(.S_AXI_ACLK(clk),.S_AXI_ARESETN(rst_n),
    .S_AXI_AWADDR(13'd0),.S_AXI_AWPROT(3'd0),.S_AXI_AWVALID(1'b0),.S_AXI_WDATA(32'd0),.S_AXI_WSTRB(4'd0),
    .S_AXI_WVALID(1'b0),.S_AXI_BREADY(1'b1),.S_AXI_ARADDR(13'd0),.S_AXI_ARPROT(3'd0),.S_AXI_ARVALID(1'b0),
    .S_AXI_RREADY(1'b1),.enb(enb),.web(web),.addrb(addrb),.dinb(dinb),.doutb(doutb));
  // student: passthrough z losowym dlawieniem
  reg go=1; always @(posedge clk) go <= ($random & 3)!=0;
  wire o_v = s_v & go; wire o_r; assign s_r = o_r & go;
  wire done, ovf; wire [11:0] oc; wire wa_en, wa_we; wire [11:0] wa_addr; wire [15:0] wa_d;
  write_fsm wf(.clk(clk),.resetn(rst_n),.start_pulse(start),
    .stu_tdata(s_d+16'h0001),.stu_tvalid(o_v),.stu_tready(o_r),.stu_tlast(s_l),
    .status_done(done),.overflow(ovf),.out_count(oc),
    .bram_addr_a(wa_addr),.bram_din_a(wa_d),.bram_we_a(wa_we),.bram_en_a(wa_en));
  bram_out_mem bout(.clk(clk),.ena(wa_en),.wea(wa_we),.addra_smp(wa_addr),.dina(wa_d));

  // rejestr probek przyjetych przez capture
  reg [15:0] cap [0:4095]; integer nc;
  always @(posedge clk) if (dut.state==3'd1 && xv && xr) begin cap[nc]<=xd; nc<=nc+1; end

  integer errs=0, k, N;
  task run(input integer n);
    integer w; reg [15:0] ein, eout, gin, gout;
    begin
      nc=0; count=n; @(posedge clk); start<=1; @(posedge clk); start<=0;
      @(posedge clk); @(posedge clk); wait(done); @(posedge clk); @(posedge clk);
      if (oc!=n) begin $display("N=%0d out_count=%0d BLAD",n,oc); errs=errs+1; end
      for (k=0;k<n;k=k+1) begin
        w=k>>1;
        gin  = k[0] ? bin.mem[w][31:16]  : bin.mem[w][15:0];
        gout = k[0] ? bout.mem[w][31:16] : bout.mem[w][15:0];
        if (gin!==cap[k] || gout!==cap[k]+16'h1) begin
          $display("N=%0d k=%0d cap=%h in=%h out=%h BLAD",n,k,cap[k],gin,gout); errs=errs+1; end
        if (k>0 && cap[k]!==cap[k-1]+16'h10) begin $display("N=%0d k=%0d nieciaglosc",n,k); errs=errs+1; end
      end
      if (n[0] && bin.mem[(n-1)>>1][31:16]!==16'h0) begin $display("N=%0d gorna pol. != 0",n); errs=errs+1; end
      if (busy) begin $display("N=%0d busy po done",n); errs=errs+1; end
      $display("N=%0d OK? errs=%0d (pierwsza=%h)", n, errs, cap[0]);
    end
  endtask

  initial begin
    repeat(5) @(posedge clk); rst_n=1; repeat(50) @(posedge clk);
    run(8); repeat(100) @(posedge clk);
    run(5); repeat(30) @(posedge clk);
    run(1); repeat(30) @(posedge clk);
    run(64);
    // COUNT=0: brak startu
    count=0; @(posedge clk); start<=1; @(posedge clk); start<=0; repeat(5) @(posedge clk);
    if (dut.state!=0) begin $display("COUNT=0 wystartowal BLAD"); errs=errs+1; end
    $display("=== KONIEC, bledy: %0d ===", errs); $finish;
  end
  initial begin #20000000 $display("TIMEOUT"); $finish; end
endmodule
