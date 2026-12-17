// SPDX-License-Identifier: BSD-3-Clause
// Conventional JTAG + single-hart execution-based debug integration top.
`include "karu_ext.vh"
`include "karu_axi_defs.vh"
module karudbg_top #(
    parameter [63:0] RESET_PC=64'h8000_0000,
    parameter EXT_TIME=0, parameter NONSECURE=1, parameter SBA_ENABLE=1,
    parameter [31:0] IDCODE=32'h0000_0db3,
    parameter [63:0] AUTH_ROM_BASE=64'h0000_0000_0001_0000,
    parameter [63:0] AUTH_ROM_END=64'h0000_0000_0002_0000,
    parameter ISLAND_ROM_HEX="",
    parameter integer AUTH_WINDOW_LOG2=0
) (
    input wire  clk,
    input wire  rst,
    output wire  debug_mode_o,
    output wire  debug_resume_ack_o,
    output wire  trap,
    input wire  irq,
    input wire  irq_software,
    input wire  irq_external_m,
    input wire  irq_external_s,
    input wire [63:0] time_in,
    input wire [31:0] uncache_page,
    input wire [31:0] hpm_events,
    output wire  cache_flush_req,
    output wire  cache_flush_invalidate,
    input wire  cache_flush_done,
    output wire [`AXI_ID_W-1:0] imem_arid,
    output wire [`AXI_ADDR_W-1:0] imem_araddr,
    output wire [`AXI_LEN_W-1:0] imem_arlen,
    output wire [`AXI_SIZE_W-1:0] imem_arsize,
    output wire [`AXI_BURST_W-1:0] imem_arburst,
    output wire [`AXI_PROT_W-1:0] imem_arprot,
    output wire  imem_arvalid,
    input wire  imem_arready,
    input wire [`AXI_ID_W-1:0] imem_rid,
    input wire [`AXI_DATA_W-1:0] imem_rdata,
    input wire [`AXI_RESP_W-1:0] imem_rresp,
    input wire  imem_rlast,
    input wire  imem_rvalid,
    output wire  imem_rready,
    output wire [`AXI_ID_W-1:0] dmem_arid,
    output wire [`AXI_ADDR_W-1:0] dmem_araddr,
    output wire [`AXI_LEN_W-1:0] dmem_arlen,
    output wire [`AXI_SIZE_W-1:0] dmem_arsize,
    output wire [`AXI_BURST_W-1:0] dmem_arburst,
    output wire [`AXI_PROT_W-1:0] dmem_arprot,
    output wire  dmem_arvalid,
    input wire  dmem_arready,
    input wire [`AXI_ID_W-1:0] dmem_rid,
    input wire [`AXI_DATA_W-1:0] dmem_rdata,
    input wire [`AXI_RESP_W-1:0] dmem_rresp,
    input wire  dmem_rlast,
    input wire  dmem_rvalid,
    output wire  dmem_rready,
    output wire [`AXI_ID_W-1:0] dmem_awid,
    output wire [`AXI_ADDR_W-1:0] dmem_awaddr,
    output wire [`AXI_LEN_W-1:0] dmem_awlen,
    output wire [`AXI_SIZE_W-1:0] dmem_awsize,
    output wire [`AXI_BURST_W-1:0] dmem_awburst,
    output wire [`AXI_PROT_W-1:0] dmem_awprot,
    output wire  dmem_awvalid,
    input wire  dmem_awready,
    output wire [`AXI_DATA_W-1:0] dmem_wdata,
    output wire [`AXI_STRB_W-1:0] dmem_wstrb,
    output wire  dmem_wlast,
    output wire  dmem_wvalid,
    input wire  dmem_wready,
    input wire [`AXI_ID_W-1:0] dmem_bid,
    input wire [`AXI_RESP_W-1:0] dmem_bresp,
    input wire  dmem_bvalid,
    output wire  dmem_bready,
    input wire  hart_reset_i,
    output wire  ndmreset_o,
    input wire  tck,
    input wire  tms,
    input wire  tdi,
    input wire  trst_n,
    output wire  tdo,
    output wire  tdo_oe
`ifdef KARU_DBG_AUTH
    ,
    input wire [1:0] lc_i,
    input wire hold_strap_i,
    input wire revoke_i,
    output wire auth_reset_o
`endif
`ifdef KARU_EN_ZKR
    ,
    input wire [63:0] zkr_rdata_i,
    output wire zkr_fire_o,
    output wire [1:0] zkr_sel_o,
    output wire zkr_we_o,
    output wire [63:0] zkr_wdata_o
`endif
);
    wire req_valid, req_ready, resp_valid, resp_ready, dmi_reset;
    wire [6:0] req_addr;
    wire [1:0] req_op, resp_op;
    wire [31:0] req_data, resp_data;
    // The core/DM reset rst is synchronous to clk and reaches no
    // asynchronous pin. trst_n is the only asynchronous reset: it goes from
    // the port straight to the reset pins of the TCK registers (TAP, DTM and
    // the TCK side of the DMI crossing), through no gate and no register.
    // The integration must hold trst_n low during power-on reset, so that
    // every assertion of rst also resets the TCK side. It must release
    // trst_n with recovery and removal met at those pins: while tck is
    // stopped, or from a tck reset synchronizer of its own (dbg/README.md).
    karudbg_jtag #(.IDCODE(IDCODE)) dtm (.clk(clk),.rst(rst),
        .tck(tck),.tms(tms),.tdi(tdi),.trst_n(trst_n),.tdo(tdo),.tdo_oe(tdo_oe),
        .dmi_reset_o(dmi_reset),
        .req_valid_o(req_valid),.req_ready_i(req_ready),.req_addr_o(req_addr),
        .req_op_o(req_op),.req_data_o(req_data),.resp_valid_i(resp_valid),
        .resp_ready_o(resp_ready),.resp_data_i(resp_data),.resp_op_i(resp_op));
    karudbg_core #(.RESET_PC(RESET_PC),.EXT_TIME(EXT_TIME),.NONSECURE(NONSECURE),.SBA_ENABLE(SBA_ENABLE),
        .AUTH_ROM_BASE(AUTH_ROM_BASE),.AUTH_ROM_END(AUTH_ROM_END),.ISLAND_ROM_HEX(ISLAND_ROM_HEX),
        .AUTH_WINDOW_LOG2(AUTH_WINDOW_LOG2)) system (
        .clk(clk),
        .rst(rst),
        .debug_mode_o(debug_mode_o),
        .debug_resume_ack_o(debug_resume_ack_o),
        .trap(trap),
        .irq(irq),
        .irq_software(irq_software),
        .irq_external_m(irq_external_m),
        .irq_external_s(irq_external_s),
        .time_in(time_in),
        .uncache_page(uncache_page),
        .hpm_events(hpm_events),
        .cache_flush_req(cache_flush_req),
        .cache_flush_invalidate(cache_flush_invalidate),
        .cache_flush_done(cache_flush_done),
        .imem_arid(imem_arid),
        .imem_araddr(imem_araddr),
        .imem_arlen(imem_arlen),
        .imem_arsize(imem_arsize),
        .imem_arburst(imem_arburst),
        .imem_arprot(imem_arprot),
        .imem_arvalid(imem_arvalid),
        .imem_arready(imem_arready),
        .imem_rid(imem_rid),
        .imem_rdata(imem_rdata),
        .imem_rresp(imem_rresp),
        .imem_rlast(imem_rlast),
        .imem_rvalid(imem_rvalid),
        .imem_rready(imem_rready),
        .dmem_arid(dmem_arid),
        .dmem_araddr(dmem_araddr),
        .dmem_arlen(dmem_arlen),
        .dmem_arsize(dmem_arsize),
        .dmem_arburst(dmem_arburst),
        .dmem_arprot(dmem_arprot),
        .dmem_arvalid(dmem_arvalid),
        .dmem_arready(dmem_arready),
        .dmem_rid(dmem_rid),
        .dmem_rdata(dmem_rdata),
        .dmem_rresp(dmem_rresp),
        .dmem_rlast(dmem_rlast),
        .dmem_rvalid(dmem_rvalid),
        .dmem_rready(dmem_rready),
        .dmem_awid(dmem_awid),
        .dmem_awaddr(dmem_awaddr),
        .dmem_awlen(dmem_awlen),
        .dmem_awsize(dmem_awsize),
        .dmem_awburst(dmem_awburst),
        .dmem_awprot(dmem_awprot),
        .dmem_awvalid(dmem_awvalid),
        .dmem_awready(dmem_awready),
        .dmem_wdata(dmem_wdata),
        .dmem_wstrb(dmem_wstrb),
        .dmem_wlast(dmem_wlast),
        .dmem_wvalid(dmem_wvalid),
        .dmem_wready(dmem_wready),
        .dmem_bid(dmem_bid),
        .dmem_bresp(dmem_bresp),
        .dmem_bvalid(dmem_bvalid),
        .dmem_bready(dmem_bready),
        .hart_reset_i(hart_reset_i),
        .ndmreset_o(ndmreset_o),
        .dmi_reset_i(dmi_reset),.dmi_req_valid_i(req_valid),.dmi_req_ready_o(req_ready),
        .dmi_req_addr_i(req_addr),.dmi_req_op_i(req_op),.dmi_req_data_i(req_data),
        .dmi_resp_valid_o(resp_valid),.dmi_resp_ready_i(resp_ready),
        .dmi_resp_data_o(resp_data),.dmi_resp_op_o(resp_op)
`ifdef KARU_DBG_AUTH
        ,.lc_i(lc_i),.hold_strap_i(hold_strap_i),.revoke_i(revoke_i),
        .auth_reset_o(auth_reset_o)
`endif
`ifdef KARU_EN_ZKR
        ,.zkr_rdata_i(zkr_rdata_i),.zkr_fire_o(zkr_fire_o),.zkr_sel_o(zkr_sel_o),
        .zkr_we_o(zkr_we_o),.zkr_wdata_o(zkr_wdata_o)
`endif
        );
endmodule
