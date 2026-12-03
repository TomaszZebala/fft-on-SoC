// student_block.v - kontrakt v1.0 (docs/student_block_contract.md), otoczka ID 0xCAFE000A
// Wzorzec: passthrough. Student podmienia wnetrze; PORTOW NIE ZMIENIAC.
//   s_axis: int12 rozszerzony znakowo do 16 bit, TLAST na probce n_samples-1
//   m_axis: slowa 16 bit, TLAST obowiazkowy na ostatnim slowie

module student_block (
    input  wire        clk,            // 100 MHz
    input  wire        resetn,         // synchroniczny, aktywny niskim (takze po ABORT)
    input  wire        start,          // impuls 1 cykl: nowa ramka
    input  wire [12:0] n_samples,      // N tej ramki, 1..4096
    input  wire [15:0] s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire        s_axis_tlast,
    output wire [15:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire        m_axis_tlast
);
    assign m_axis_tdata  = s_axis_tdata;
    assign m_axis_tvalid = s_axis_tvalid;
    assign m_axis_tlast  = s_axis_tlast;
    assign s_axis_tready = m_axis_tready;
endmodule