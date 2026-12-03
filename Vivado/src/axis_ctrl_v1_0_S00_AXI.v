`timescale 1 ns / 1 ps

// axis_ctrl_v1_0_S00_AXI.v
// Rejestry kontrolne, wariant XADC/AD2 z wlasnymi pamieciami (bram_axil_cap/out).
//   0x00 CTRL   [0]=START (W1P, self-clear) -> xadc_capture_reader.start i write_fsm.start_pulse
//               [1]=TEST  (poziom) 1 = zrodlo licznik zamiast XADC
//               [2]=ABORT (W1P) powrot readera i write_fsm do IDLE; zapis nadpisuje tez TEST
//               Pelny reset PL (z blokiem studenta): SLCR FPGA_RST_CTRL 0xF8000240 (bit0).
//   0x04 COUNT  [24:0] liczba probek (reader przycina do 4096)
//   0x08 STATUS [0]=running(busy readera) [1]=done [2]=overflow [3]=cap_err [16:4]=out_count  (RO)
//   0x0C ID     0xCAFE000A
//   0x10 DIAG   [7:0]eoc [15:8]drdy [23:16]drp_timeout [24]rd_busy [25]dropped  (RO, z xadc_drp_axis)

	module axis_ctrl_v1_0_S00_AXI #
	(
		parameter integer C_S_AXI_DATA_WIDTH	= 32,
		parameter integer C_S_AXI_ADDR_WIDTH	= 5
	)
	(
		// ---- User ports ----
		output wire        start_pulse,
		output wire [24:0] count,
		output wire        test_mode,       // CTRL[1] -> xadc_capture_reader.test_mode
		output wire        abort,           // CTRL[2] (W1P, 3 cykle) -> reader.abort, write_fsm.abort
		input  wire        status_running,  // <- xadc_capture_reader.busy
		input  wire        status_done,     // <- write_fsm
		input  wire        overflow,        // <- write_fsm
		input  wire [12:0] out_count,       // <- write_fsm (0..4096)
		input  wire        cap_err,         // <- xadc_capture_reader.cap_err
		input  wire [31:0] diag,            // <- xadc_drp_axis.diag

		input wire  S_AXI_ACLK,
		input wire  S_AXI_ARESETN,
		input wire [C_S_AXI_ADDR_WIDTH-1 : 0] S_AXI_AWADDR,
		input wire [2 : 0] S_AXI_AWPROT,
		input wire  S_AXI_AWVALID,
		output wire  S_AXI_AWREADY,
		input wire [C_S_AXI_DATA_WIDTH-1 : 0] S_AXI_WDATA,
		input wire [(C_S_AXI_DATA_WIDTH/8)-1 : 0] S_AXI_WSTRB,
		input wire  S_AXI_WVALID,
		output wire  S_AXI_WREADY,
		output wire [1 : 0] S_AXI_BRESP,
		output wire  S_AXI_BVALID,
		input wire  S_AXI_BREADY,
		input wire [C_S_AXI_ADDR_WIDTH-1 : 0] S_AXI_ARADDR,
		input wire [2 : 0] S_AXI_ARPROT,
		input wire  S_AXI_ARVALID,
		output wire  S_AXI_ARREADY,
		output wire [C_S_AXI_DATA_WIDTH-1 : 0] S_AXI_RDATA,
		output wire [1 : 0] S_AXI_RRESP,
		output wire  S_AXI_RVALID,
		input wire  S_AXI_RREADY
	);

	reg [C_S_AXI_ADDR_WIDTH-1 : 0] 	axi_awaddr;
	reg  	axi_awready;
	reg  	axi_wready;
	reg [1 : 0] 	axi_bresp;
	reg  	axi_bvalid;
	reg [C_S_AXI_ADDR_WIDTH-1 : 0] 	axi_araddr;
	reg  	axi_arready;
	reg [C_S_AXI_DATA_WIDTH-1 : 0] 	axi_rdata;
	reg [1 : 0] 	axi_rresp;
	reg  	axi_rvalid;

	localparam integer ADDR_LSB = (C_S_AXI_DATA_WIDTH/32) + 1;
	localparam integer OPT_MEM_ADDR_BITS = 2;

	reg [C_S_AXI_DATA_WIDTH-1:0]	slv_reg0;
	reg [C_S_AXI_DATA_WIDTH-1:0]	slv_reg1;
	reg [C_S_AXI_DATA_WIDTH-1:0]	slv_reg2;
	reg [C_S_AXI_DATA_WIDTH-1:0]	slv_reg3;
	wire	 slv_reg_rden;
	wire	 slv_reg_wren;
	reg [C_S_AXI_DATA_WIDTH-1:0]	 reg_data_out;
	integer	 byte_index;
	reg	 aw_en;
	reg  start_reg;
	reg  [1:0] abort_cnt;

	assign S_AXI_AWREADY	= axi_awready;
	assign S_AXI_WREADY	= axi_wready;
	assign S_AXI_BRESP	= axi_bresp;
	assign S_AXI_BVALID	= axi_bvalid;
	assign S_AXI_ARREADY	= axi_arready;
	assign S_AXI_RDATA	= axi_rdata;
	assign S_AXI_RRESP	= axi_rresp;
	assign S_AXI_RVALID	= axi_rvalid;

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 ) begin
	      axi_awready <= 1'b0;
	      aw_en <= 1'b1;
	  end else begin
	      if (~axi_awready && S_AXI_AWVALID && S_AXI_WVALID && aw_en) begin
	          axi_awready <= 1'b1;
	          aw_en <= 1'b0;
	      end else if (S_AXI_BREADY && axi_bvalid) begin
	          aw_en <= 1'b1;
	          axi_awready <= 1'b0;
	      end else begin
	          axi_awready <= 1'b0;
	      end
	  end
	end

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 )
	      axi_awaddr <= 0;
	  else if (~axi_awready && S_AXI_AWVALID && S_AXI_WVALID && aw_en)
	      axi_awaddr <= S_AXI_AWADDR;
	end

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 )
	      axi_wready <= 1'b0;
	  else if (~axi_wready && S_AXI_WVALID && S_AXI_AWVALID && aw_en )
	      axi_wready <= 1'b1;
	  else
	      axi_wready <= 1'b0;
	end

	assign slv_reg_wren = axi_wready && S_AXI_WVALID && axi_awready && S_AXI_AWVALID;

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 ) begin
	      slv_reg0 <= 0;
	      slv_reg1 <= 0;
	      slv_reg2 <= 0;
	      slv_reg3 <= 0;
	  end else if (slv_reg_wren) begin
	      case ( axi_awaddr[ADDR_LSB+OPT_MEM_ADDR_BITS:ADDR_LSB] )
	        3'h0: for ( byte_index = 0; byte_index <= (C_S_AXI_DATA_WIDTH/8)-1; byte_index = byte_index+1 )
	                if ( S_AXI_WSTRB[byte_index] == 1 ) slv_reg0[(byte_index*8) +: 8] <= S_AXI_WDATA[(byte_index*8) +: 8];
	        3'h1: for ( byte_index = 0; byte_index <= (C_S_AXI_DATA_WIDTH/8)-1; byte_index = byte_index+1 )
	                if ( S_AXI_WSTRB[byte_index] == 1 ) slv_reg1[(byte_index*8) +: 8] <= S_AXI_WDATA[(byte_index*8) +: 8];
	        3'h2: for ( byte_index = 0; byte_index <= (C_S_AXI_DATA_WIDTH/8)-1; byte_index = byte_index+1 )
	                if ( S_AXI_WSTRB[byte_index] == 1 ) slv_reg2[(byte_index*8) +: 8] <= S_AXI_WDATA[(byte_index*8) +: 8];
	        3'h3: for ( byte_index = 0; byte_index <= (C_S_AXI_DATA_WIDTH/8)-1; byte_index = byte_index+1 )
	                if ( S_AXI_WSTRB[byte_index] == 1 ) slv_reg3[(byte_index*8) +: 8] <= S_AXI_WDATA[(byte_index*8) +: 8];
	        default: ;
	      endcase
	  end
	end

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 ) begin
	      axi_bvalid  <= 0;
	      axi_bresp   <= 2'b0;
	  end else if (axi_awready && S_AXI_AWVALID && ~axi_bvalid && axi_wready && S_AXI_WVALID) begin
	      axi_bvalid <= 1'b1;
	      axi_bresp  <= 2'b0;
	  end else if (S_AXI_BREADY && axi_bvalid) begin
	      axi_bvalid <= 1'b0;
	  end
	end

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 ) begin
	      axi_arready <= 1'b0;
	      axi_araddr  <= 0;
	  end else if (~axi_arready && S_AXI_ARVALID) begin
	      axi_arready <= 1'b1;
	      axi_araddr  <= S_AXI_ARADDR;
	  end else begin
	      axi_arready <= 1'b0;
	  end
	end

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 ) begin
	      axi_rvalid <= 0;
	      axi_rresp  <= 0;
	  end else if (axi_arready && S_AXI_ARVALID && ~axi_rvalid) begin
	      axi_rvalid <= 1'b1;
	      axi_rresp  <= 2'b0;
	  end else if (axi_rvalid && S_AXI_RREADY) begin
	      axi_rvalid <= 1'b0;
	  end
	end

	assign slv_reg_rden = axi_arready & S_AXI_ARVALID & ~axi_rvalid;
	always @(*) begin
	  case ( axi_araddr[ADDR_LSB+OPT_MEM_ADDR_BITS:ADDR_LSB] )
	    3'h0 : reg_data_out = {29'b0, abort, slv_reg0[1], start_reg};
	    3'h1 : reg_data_out = slv_reg1;
	    3'h2 : reg_data_out = {15'b0, out_count, cap_err, overflow, status_done, status_running};
	    3'h3 : reg_data_out = 32'hCAFE_000A;
	    3'h4 : reg_data_out = diag;
	    default : reg_data_out = 0;
	  endcase
	end

	always @( posedge S_AXI_ACLK ) begin
	  if ( S_AXI_ARESETN == 1'b0 )
	      axi_rdata  <= 0;
	  else if (slv_reg_rden)
	      axi_rdata <= reg_data_out;
	end

	// ---- User logic ----
	assign count     = slv_reg1[24:0];
	assign test_mode = slv_reg0[1];

	always @(posedge S_AXI_ACLK) begin
	    if (S_AXI_ARESETN == 1'b0)
	        start_reg <= 1'b0;
	    else if (slv_reg_wren && axi_awaddr[ADDR_LSB+OPT_MEM_ADDR_BITS:ADDR_LSB] == 3'h0
	                          && S_AXI_WSTRB[0] && S_AXI_WDATA[0])
	        start_reg <= 1'b1;
	    else
	        start_reg <= 1'b0;
	end
	assign start_pulse = start_reg;

	// ABORT: impuls rozciagniety do 3 cykli
	always @(posedge S_AXI_ACLK) begin
	    if (S_AXI_ARESETN == 1'b0)
	        abort_cnt <= 2'd0;
	    else if (slv_reg_wren && axi_awaddr[ADDR_LSB+OPT_MEM_ADDR_BITS:ADDR_LSB] == 3'h0
	                          && S_AXI_WSTRB[0] && S_AXI_WDATA[2])
	        abort_cnt <= 2'd3;
	    else if (abort_cnt != 2'd0)
	        abort_cnt <= abort_cnt - 1'b1;
	end
	assign abort = (abort_cnt != 2'd0);

	endmodule