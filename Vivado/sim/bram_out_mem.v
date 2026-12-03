// model portu A bram_axil_out (tylko zapis) do symulacji
module bram_out_mem(input clk, input ena, input wea, input [11:0] addra_smp, input [15:0] dina);
  reg [31:0] mem [0:2047];
  integer i; initial for (i=0;i<2048;i=i+1) mem[i]=32'hFFFFFFFF;
  always @(posedge clk) if (ena && wea) begin
    if (addra_smp[0]) mem[addra_smp[11:1]][31:16] <= dina; else mem[addra_smp[11:1]][15:0] <= dina; end
endmodule
