// SPDX-License-Identifier: BSD-3-Clause
// Trusted boot island (plan 1.1, lemma C9) for KARU_DBG_AUTH integrations.
//
// A filter between the core's imem/dmem AXI ports (up_*) and the rest of the
// core-side routing (dn_*). Requests whose address lies in the island window
// [0, 2^WIN_AW) and inside the island ROM or SRAM range are served by island
// memory and never reach dn_*. Each channel records, at AR/AW acceptance,
// that a transaction is outstanding and whether it is an island one. An
// external R or B beat reaches the core only for an outstanding external
// transaction accepted in an earlier cycle; one arriving before, at or after
// an island request's acceptance is never forwarded or consumed (cut K3). The island is reachable only
// from these hart ports: it sits before karudbg_bus joins SBA and before any
// external fabric. Requests below 0x8000_0000 are single-beat (I-cache and
// D-cache keep device/boot targets uncached); bursts are answered SLVERR by
// karudbg_axi without touching memory.
//
// imem may fetch only from the ROM; a fetch from SRAM is answered SLVERR.
// dmem may read ROM and SRAM and write SRAM; a ROM write is SLVERR.
//
// The two memories come in two forms.
//   The model (simulation and FPGA): arrays in this module, the ROM loaded
//     from ROM_HEX by an initial block, read in the cycle of the request.
//   Behind a boundary (KARU_ASIC, or one of the defines below): the modules
//     karudbg_island_rom and karudbg_island_sram, single port, read data one
//     clock after the address, as memory macros give it. The island holds a
//     bridge's request for the extra clock and shares the ROM's one port
//     between the two bridges. With KARU_ASIC this file has no initial block.
//       KARU_DBG_ISLAND_ROM_EXTERNAL  karudbg_island_rom is in another source
//         file: the one that flow/asic/island_rom.py writes from the ROM
//         image (the contents as constant logic), or the integration's own
//         around a ROM macro. A build with KARU_ASIC and KARU_DBG_AUTH needs
//         it and stops without it: synthesis ignores the initial block of a
//         ROM model, and the hart, whose reset PC is in this ROM, would have
//         nothing to run.
//       KARU_DBG_ISLAND_SRAM_EXTERNAL  karudbg_island_sram is in another
//         source file, around an SRAM macro. Without it the SRAM is the
//         module below, plain RTL that maps to flip-flops.
//       KARU_DBG_ISLAND_SYNC  the boundary without KARU_ASIC, for simulation:
//         the ROM is the module below, loaded from ROM_HEX.
//       KARU_DBG_ISLAND_MODEL  keeps the model whatever else is defined, for
//         simulations that define KARU_ASIC for the rest of the design. It
//         is a simulation's option: with SYNTHESIS defined it does nothing,
//         so it cannot take a synthesis past the stop for a missing ROM.
`include "karu_axi_defs.vh"
`ifdef KARU_DBG_ISLAND_MODEL
`ifndef SYNTHESIS
`ifndef KARU_DBG_ISLAND_MODEL_SIM
`define KARU_DBG_ISLAND_MODEL_SIM
`endif
`endif
`endif
`ifndef KARU_DBG_ISLAND_MODEL_SIM
`ifdef KARU_ASIC
`ifndef KARU_DBG_ISLAND_SYNC
`define KARU_DBG_ISLAND_SYNC
`endif
`endif
`ifdef KARU_DBG_ISLAND_ROM_EXTERNAL
`ifndef KARU_DBG_ISLAND_SYNC
`define KARU_DBG_ISLAND_SYNC
`endif
`endif
`ifdef KARU_DBG_ISLAND_SRAM_EXTERNAL
`ifndef KARU_DBG_ISLAND_SYNC
`define KARU_DBG_ISLAND_SYNC
`endif
`endif
`endif

// The island's two memories behind their boundary. They stand before the
// island so that it stays the last module of this file, which is where the
// proof scripts add their property blocks. Both have one port and words of
// 64 bits. addr_i counts words from the start of the memory, has
// AW = clog2(words) bits and is below the number of words in every access.
// A cycle with en_i high is an access; read data is on rdata_o from the next
// clock edge and stays until the next read. The island is the only user of
// both, and nothing else may reach them (flow/asic/README.md, the handoff
// obligations).

// ---- the ROM: the window code ----
// An external karudbg_island_rom has the parameter AW and these ports.
`ifndef KARU_DBG_ISLAND_ROM_EXTERNAL
`ifndef KARU_DBG_ISLAND_MODEL_SIM
`ifdef KARU_ASIC
`ifdef KARU_DBG_AUTH
// An ASIC build with authentication and no ROM contents stops here. The file
// named does not exist; its name says what the build lacks.
`define KARU_DBG_ISLAND_STOP "KARU_DBG_ISLAND_ROM_EXTERNAL_is_required_with_KARU_ASIC_and_KARU_DBG_AUTH.vh"
`include `KARU_DBG_ISLAND_STOP
`endif
`define KARU_DBG_ISLAND_ROM_ZERO
`endif
`endif
module karudbg_island_rom #(
    parameter integer WORDS = 8192,
    parameter integer AW = 13,
    parameter HEX = ""
) (
    input wire clk,
    input wire en_i,
    input wire [AW-1:0] addr_i,
    output reg [63:0] rdata_o
);
`ifdef KARU_DBG_ISLAND_ROM_ZERO
    // KARU_ASIC without KARU_DBG_AUTH: the design has no island and nothing
    // instantiates this module. It reads as zero and has no initial block.
    always @(posedge clk) begin
        if (en_i) rdata_o <= 64'b0;
    end
`else
    // The model, for simulation: the image HEX, read by an initial block.
    // Not for synthesis, which would leave the ROM without contents.
    reg [63:0] rom [0:WORDS-1];
    integer k;
    initial begin
        for (k = 0; k < WORDS; k = k + 1) rom[k] = 64'b0;
        if (HEX != "") $readmemh(HEX, rom);
    end
    always @(posedge clk) begin
        if (en_i) rdata_o <= rom[addr_i];
    end
`endif
endmodule
`endif

// ---- the SRAM: the window code's working memory ----
// Bytes of a word are written where be_i is set, in a cycle with en_i and
// we_i; such a cycle need not keep rdata_o. Not reset and not initialised: it
// keeps its contents across the hart's resets, as the model does. An external
// karudbg_island_sram has the parameters WORDS and AW and these ports.
`ifndef KARU_DBG_ISLAND_SRAM_EXTERNAL
module karudbg_island_sram #(
    parameter integer WORDS = 2048,
    parameter integer AW = 11
) (
    input wire clk,
    input wire en_i,
    input wire we_i,
    input wire [7:0] be_i,
    input wire [AW-1:0] addr_i,
    input wire [63:0] wdata_i,
    output reg [63:0] rdata_o
);
    reg [63:0] sram [0:WORDS-1];
    integer k;
    always @(posedge clk) begin
        if (en_i) begin
            if (we_i) begin
                for (k = 0; k < 8; k = k + 1)
                    if (be_i[k]) sram[addr_i][8*k +: 8] <= wdata_i[8*k +: 8];
            end else rdata_o <= sram[addr_i];
        end
    end
endmodule
`endif

module karudbg_island #(
    parameter integer WIN_AW = 18,                 // island window [0, 256 KB)
    parameter [31:0] ROM_BASE = 32'h0001_0000,
    parameter [31:0] ROM_END = 32'h0002_0000,
    parameter [31:0] SRAM_BASE = 32'h0002_0000,
    parameter [31:0] SRAM_END = 32'h0002_4000,
    parameter ROM_HEX = ""
) (
    input wire clk,
    input wire rst,
    // imem: up (core) side
    input wire [`AXI_ID_W-1:0] up_imem_arid, input wire [`AXI_ADDR_W-1:0] up_imem_araddr,
    input wire [`AXI_LEN_W-1:0] up_imem_arlen, input wire [`AXI_SIZE_W-1:0] up_imem_arsize,
    input wire [`AXI_BURST_W-1:0] up_imem_arburst, input wire [`AXI_PROT_W-1:0] up_imem_arprot,
    input wire up_imem_arvalid, output wire up_imem_arready,
    output wire [`AXI_ID_W-1:0] up_imem_rid, output wire [`AXI_DATA_W-1:0] up_imem_rdata,
    output wire [`AXI_RESP_W-1:0] up_imem_rresp, output wire up_imem_rlast,
    output wire up_imem_rvalid, input wire up_imem_rready,
    // imem: down side
    output wire [`AXI_ID_W-1:0] dn_imem_arid, output wire [`AXI_ADDR_W-1:0] dn_imem_araddr,
    output wire [`AXI_LEN_W-1:0] dn_imem_arlen, output wire [`AXI_SIZE_W-1:0] dn_imem_arsize,
    output wire [`AXI_BURST_W-1:0] dn_imem_arburst, output wire [`AXI_PROT_W-1:0] dn_imem_arprot,
    output wire dn_imem_arvalid, input wire dn_imem_arready,
    input wire [`AXI_ID_W-1:0] dn_imem_rid, input wire [`AXI_DATA_W-1:0] dn_imem_rdata,
    input wire [`AXI_RESP_W-1:0] dn_imem_rresp, input wire dn_imem_rlast,
    input wire dn_imem_rvalid, output wire dn_imem_rready,
    // dmem: up (core) side
    input wire [`AXI_ID_W-1:0] up_dmem_arid, input wire [`AXI_ADDR_W-1:0] up_dmem_araddr,
    input wire [`AXI_LEN_W-1:0] up_dmem_arlen, input wire [`AXI_SIZE_W-1:0] up_dmem_arsize,
    input wire [`AXI_BURST_W-1:0] up_dmem_arburst, input wire [`AXI_PROT_W-1:0] up_dmem_arprot,
    input wire up_dmem_arvalid, output wire up_dmem_arready,
    output wire [`AXI_ID_W-1:0] up_dmem_rid, output wire [`AXI_DATA_W-1:0] up_dmem_rdata,
    output wire [`AXI_RESP_W-1:0] up_dmem_rresp, output wire up_dmem_rlast,
    output wire up_dmem_rvalid, input wire up_dmem_rready,
    input wire [`AXI_ID_W-1:0] up_dmem_awid, input wire [`AXI_ADDR_W-1:0] up_dmem_awaddr,
    input wire [`AXI_LEN_W-1:0] up_dmem_awlen, input wire [`AXI_SIZE_W-1:0] up_dmem_awsize,
    input wire [`AXI_BURST_W-1:0] up_dmem_awburst, input wire [`AXI_PROT_W-1:0] up_dmem_awprot,
    input wire up_dmem_awvalid, output wire up_dmem_awready,
    input wire [`AXI_DATA_W-1:0] up_dmem_wdata, input wire [`AXI_STRB_W-1:0] up_dmem_wstrb,
    input wire up_dmem_wlast, input wire up_dmem_wvalid, output wire up_dmem_wready,
    output wire [`AXI_ID_W-1:0] up_dmem_bid, output wire [`AXI_RESP_W-1:0] up_dmem_bresp,
    output wire up_dmem_bvalid, input wire up_dmem_bready,
    // dmem: down side
    output wire [`AXI_ID_W-1:0] dn_dmem_arid, output wire [`AXI_ADDR_W-1:0] dn_dmem_araddr,
    output wire [`AXI_LEN_W-1:0] dn_dmem_arlen, output wire [`AXI_SIZE_W-1:0] dn_dmem_arsize,
    output wire [`AXI_BURST_W-1:0] dn_dmem_arburst, output wire [`AXI_PROT_W-1:0] dn_dmem_arprot,
    output wire dn_dmem_arvalid, input wire dn_dmem_arready,
    input wire [`AXI_ID_W-1:0] dn_dmem_rid, input wire [`AXI_DATA_W-1:0] dn_dmem_rdata,
    input wire [`AXI_RESP_W-1:0] dn_dmem_rresp, input wire dn_dmem_rlast,
    input wire dn_dmem_rvalid, output wire dn_dmem_rready,
    output wire [`AXI_ID_W-1:0] dn_dmem_awid, output wire [`AXI_ADDR_W-1:0] dn_dmem_awaddr,
    output wire [`AXI_LEN_W-1:0] dn_dmem_awlen, output wire [`AXI_SIZE_W-1:0] dn_dmem_awsize,
    output wire [`AXI_BURST_W-1:0] dn_dmem_awburst, output wire [`AXI_PROT_W-1:0] dn_dmem_awprot,
    output wire dn_dmem_awvalid, input wire dn_dmem_awready,
    output wire [`AXI_DATA_W-1:0] dn_dmem_wdata, output wire [`AXI_STRB_W-1:0] dn_dmem_wstrb,
    output wire dn_dmem_wlast, output wire dn_dmem_wvalid, input wire dn_dmem_wready,
    input wire [`AXI_ID_W-1:0] dn_dmem_bid, input wire [`AXI_RESP_W-1:0] dn_dmem_bresp,
    input wire dn_dmem_bvalid, output wire dn_dmem_bready
);
    localparam integer ROM_WORDS = (ROM_END - ROM_BASE) / 8;
    localparam integer SRAM_WORDS = (SRAM_END - SRAM_BASE) / 8;
`ifndef KARU_DBG_ISLAND_SYNC
    reg [63:0] rom [0:ROM_WORDS-1];
    reg [63:0] sram [0:SRAM_WORDS-1];
`endif
    reg im_owner, dr_owner, dw_owner, dw_active;
    reg im_out, dr_out;              // a read is outstanding on the channel
    wire im_sel, dr_sel, dw_sel, dw_route, dw_route_valid;
    // island bridges
    wire i_arready, i_rlast, i_rvalid;
    wire [`AXI_ID_W-1:0] i_rid;
    wire [63:0] i_rdata;
    wire [1:0] i_rresp;
    wire d_arready, d_rlast, d_rvalid, d_awready, d_wready, d_bvalid;
    wire [`AXI_ID_W-1:0] d_rid, d_bid;
    wire [63:0] d_rdata;
    wire [1:0] d_rresp, d_bresp;
    wire i_req, i_write, d_req, d_write;
    wire [WIN_AW-1:0] i_addr, d_addr;
    wire [63:0] i_wdata, d_wdata;
    wire [7:0] i_be, d_be;
    reg [63:0] i_rdata_mem, d_rdata_mem;
    reg i_err, d_err;
    wire i_ready, d_ready;
    wire i_in_rom, d_in_rom, d_in_sram;
`ifndef KARU_DBG_ISLAND_SYNC
    integer k;
`endif

    function in_island;
        input [`AXI_ADDR_W-1:0] a;
        begin
            in_island = ({32'b0, a} >= {32'b0, ROM_BASE} && {32'b0, a} < {32'b0, ROM_END}) ||
                        ({32'b0, a} >= {32'b0, SRAM_BASE} && {32'b0, a} < {32'b0, SRAM_END});
        end
    endfunction

    // ---- routing (same structure as karudbg_core's debug-page router) ----
    assign im_sel = in_island(up_imem_araddr);
    assign dr_sel = in_island(up_dmem_araddr);
    assign dw_sel = in_island(up_dmem_awaddr);
    // W may precede AW acceptance; route it by the pending AW's address.
    assign dw_route = dw_active ? dw_owner : dw_sel;
    assign dw_route_valid = dw_active || up_dmem_awvalid;

    assign dn_imem_arid = up_imem_arid;
    assign dn_imem_araddr = up_imem_araddr;
    assign dn_imem_arlen = up_imem_arlen;
    assign dn_imem_arsize = up_imem_arsize;
    assign dn_imem_arburst = up_imem_arburst;
    assign dn_imem_arprot = up_imem_arprot;
    assign dn_imem_arvalid = up_imem_arvalid && !im_sel;
    assign up_imem_arready = up_imem_arvalid && (im_sel ? i_arready : dn_imem_arready);
    assign up_imem_rid = im_owner ? i_rid : dn_imem_rid;
    assign up_imem_rdata = im_owner ? i_rdata : dn_imem_rdata;
    assign up_imem_rresp = im_owner ? i_rresp : dn_imem_rresp;
    assign up_imem_rlast = im_owner ? i_rlast : dn_imem_rlast;
    assign up_imem_rvalid = im_out && (im_owner ? i_rvalid : dn_imem_rvalid);
    assign dn_imem_rready = up_imem_rready && im_out && !im_owner;

    assign dn_dmem_arid = up_dmem_arid;
    assign dn_dmem_araddr = up_dmem_araddr;
    assign dn_dmem_arlen = up_dmem_arlen;
    assign dn_dmem_arsize = up_dmem_arsize;
    assign dn_dmem_arburst = up_dmem_arburst;
    assign dn_dmem_arprot = up_dmem_arprot;
    assign dn_dmem_arvalid = up_dmem_arvalid && !dr_sel;
    assign up_dmem_arready = up_dmem_arvalid && (dr_sel ? d_arready : dn_dmem_arready);
    assign up_dmem_rid = dr_owner ? d_rid : dn_dmem_rid;
    assign up_dmem_rdata = dr_owner ? d_rdata : dn_dmem_rdata;
    assign up_dmem_rresp = dr_owner ? d_rresp : dn_dmem_rresp;
    assign up_dmem_rlast = dr_owner ? d_rlast : dn_dmem_rlast;
    assign up_dmem_rvalid = dr_out && (dr_owner ? d_rvalid : dn_dmem_rvalid);
    assign dn_dmem_rready = up_dmem_rready && dr_out && !dr_owner;

    assign dn_dmem_awid = up_dmem_awid;
    assign dn_dmem_awaddr = up_dmem_awaddr;
    assign dn_dmem_awlen = up_dmem_awlen;
    assign dn_dmem_awsize = up_dmem_awsize;
    assign dn_dmem_awburst = up_dmem_awburst;
    assign dn_dmem_awprot = up_dmem_awprot;
    assign dn_dmem_wdata = up_dmem_wdata;
    assign dn_dmem_wstrb = up_dmem_wstrb;
    assign dn_dmem_wlast = up_dmem_wlast;
    assign dn_dmem_awvalid = up_dmem_awvalid && !dw_active && !dw_sel;
    assign up_dmem_awready = up_dmem_awvalid && !dw_active && (dw_sel ? d_awready : dn_dmem_awready);
    assign dn_dmem_wvalid = up_dmem_wvalid && dw_route_valid && !dw_route;
    assign up_dmem_wready = dw_route_valid && (dw_route ? d_wready : dn_dmem_wready);
    assign up_dmem_bid = dw_owner ? d_bid : dn_dmem_bid;
    assign up_dmem_bresp = dw_owner ? d_bresp : dn_dmem_bresp;
    assign up_dmem_bvalid = dw_active && (dw_owner ? d_bvalid : dn_dmem_bvalid);
    assign dn_dmem_bready = up_dmem_bready && dw_active && !dw_owner;

    always @(posedge clk) begin
        if (rst) begin
            im_owner <= 0; dr_owner <= 0; dw_owner <= 0; dw_active <= 0;
            im_out <= 0; dr_out <= 0;
        end else begin
            // The final beat of one read may coincide with the next AR.
            if (up_imem_rvalid && up_imem_rready && up_imem_rlast) im_out <= 0;
            if (up_dmem_rvalid && up_dmem_rready && up_dmem_rlast) dr_out <= 0;
            if (up_imem_arvalid && up_imem_arready) begin im_owner <= im_sel; im_out <= 1; end
            if (up_dmem_arvalid && up_dmem_arready) begin dr_owner <= dr_sel; dr_out <= 1; end
            if (up_dmem_awvalid && up_dmem_awready) begin dw_owner <= dw_sel; dw_active <= 1; end
            if (up_dmem_bvalid && up_dmem_bready) dw_active <= 0;
        end
    end

    // ---- island memory ----
    assign i_in_rom = {{(32-WIN_AW){1'b0}}, i_addr} >= ROM_BASE &&
                      {{(32-WIN_AW){1'b0}}, i_addr} < ROM_END;
    assign d_in_rom = {{(32-WIN_AW){1'b0}}, d_addr} >= ROM_BASE &&
                      {{(32-WIN_AW){1'b0}}, d_addr} < ROM_END;
    assign d_in_sram = {{(32-WIN_AW){1'b0}}, d_addr} >= SRAM_BASE &&
                       {{(32-WIN_AW){1'b0}}, d_addr} < SRAM_END;
`ifndef KARU_DBG_ISLAND_SYNC
    // The model: arrays, read in the cycle of the request. The ROM array and
    // its loading from ROM_HEX are for simulation and FPGA builds; synthesis
    // for an ASIC ignores an initial block, which is why KARU_ASIC takes the
    // other form below.
    initial begin
        for (k = 0; k < ROM_WORDS; k = k + 1) rom[k] = 64'b0;
        if (ROM_HEX != "") $readmemh(ROM_HEX, rom);
    end
    assign i_ready = 1'b1;
    assign d_ready = 1'b1;
    always @* begin
        i_rdata_mem = 64'b0; i_err = 1'b1;
        if (i_in_rom && !i_write) begin
            i_rdata_mem = rom[({{(32-WIN_AW){1'b0}}, i_addr} - ROM_BASE) >> 3]; i_err = 1'b0;
        end
        d_rdata_mem = 64'b0; d_err = 1'b1;
        if (d_in_rom && !d_write) begin
            d_rdata_mem = rom[({{(32-WIN_AW){1'b0}}, d_addr} - ROM_BASE) >> 3]; d_err = 1'b0;
        end else if (d_in_sram) begin
            d_rdata_mem = sram[({{(32-WIN_AW){1'b0}}, d_addr} - SRAM_BASE) >> 3]; d_err = 1'b0;
        end
    end
    always @(posedge clk) begin
        if (d_req && d_write && d_in_sram)
            for (k = 0; k < 8; k = k + 1)
                if (d_be[k]) sram[({{(32-WIN_AW){1'b0}}, d_addr} - SRAM_BASE) >> 3][8*k +: 8] <= d_wdata[8*k +: 8];
    end
`else
    // Behind the boundary: single-port memories that give read data one
    // clock after the address. A bridge holds its request, with a stable
    // address, until it sees ready, so a read takes two cycles: the address
    // in the first, data and ready in the second. A write to the SRAM takes
    // one. Requests outside the legal ranges are answered at once, with an
    // error, and reach no memory.
    //
    // The ROM has one port and two readers. A read starts when no ROM read
    // is in its data cycle; of two requests in one cycle the data bridge's
    // goes first. The other is not starved: a bridge that has been served
    // is idle for at least two cycles before its next request, and the
    // port is free in the first of them.
    //
    // A word's number in its memory is the difference of the word parts of
    // the address and of the memory's base, which is a multiple of eight
    // bytes; the bits above belong to the range checks.
    localparam integer ROM_AW = ROM_WORDS > 1 ? $clog2(ROM_WORDS) : 1;
    localparam integer SRAM_AW = SRAM_WORDS > 1 ? $clog2(SRAM_WORDS) : 1;
    wire [ROM_AW-1:0] i_rom_word, d_rom_word;
    wire [SRAM_AW-1:0] d_sram_word;
    assign i_rom_word = i_addr[ROM_AW+2:3] - ROM_BASE[ROM_AW+2:3];
    assign d_rom_word = d_addr[ROM_AW+2:3] - ROM_BASE[ROM_AW+2:3];
    assign d_sram_word = d_addr[SRAM_AW+2:3] - SRAM_BASE[SRAM_AW+2:3];
    wire i_rom_req, d_rom_req, d_sram_rd, d_sram_wr;
    assign i_rom_req = i_req && !i_write && i_in_rom;
    assign d_rom_req = d_req && !d_write && d_in_rom;
    assign d_sram_rd = d_req && !d_write && d_in_sram;
    assign d_sram_wr = d_req && d_write && d_in_sram;
    // rom_ph: the ROM's output is the word of the read that started in the
    // previous cycle; rom_d: that read is the data bridge's. sram_ph: the
    // same for an SRAM read.
    reg rom_ph, rom_d, sram_ph;
    wire rom_go, sram_go;
    assign rom_go = !rom_ph && (i_rom_req || d_rom_req);
    assign sram_go = !sram_ph && d_sram_rd;
    always @(posedge clk) begin
        if (rst) begin
            rom_ph <= 1'b0; rom_d <= 1'b0; sram_ph <= 1'b0;
        end else begin
            rom_ph <= rom_go;
            if (rom_go) rom_d <= d_rom_req;
            sram_ph <= sram_go;
        end
    end
    wire [63:0] rom_q, sram_q;
    wire [ROM_AW-1:0] rom_word;
    assign rom_word = d_rom_req ? d_rom_word : i_rom_word;
`ifdef KARU_DBG_ISLAND_ROM_EXTERNAL
    karudbg_island_rom #(.AW(ROM_AW)) u_rom (
        .clk(clk), .en_i(rom_go), .addr_i(rom_word), .rdata_o(rom_q));
`else
    karudbg_island_rom #(.WORDS(ROM_WORDS), .AW(ROM_AW), .HEX(ROM_HEX)) u_rom (
        .clk(clk), .en_i(rom_go), .addr_i(rom_word), .rdata_o(rom_q));
`endif
    karudbg_island_sram #(.WORDS(SRAM_WORDS), .AW(SRAM_AW)) u_sram (
        .clk(clk), .en_i(sram_go || d_sram_wr), .we_i(d_sram_wr), .be_i(d_be),
        .addr_i(d_sram_word), .wdata_i(d_wdata), .rdata_o(sram_q));
    assign i_ready = i_rom_req ? (rom_ph && !rom_d) : 1'b1;
    assign d_ready = d_rom_req ? (rom_ph && rom_d) : d_sram_rd ? sram_ph : 1'b1;
    always @* begin
        i_rdata_mem = 64'b0; i_err = 1'b1;
        if (i_in_rom && !i_write) begin
            i_rdata_mem = rom_q; i_err = 1'b0;
        end
        d_rdata_mem = 64'b0; d_err = 1'b1;
        if (d_in_rom && !d_write) begin
            d_rdata_mem = rom_q; d_err = 1'b0;
        end else if (d_in_sram) begin
            d_rdata_mem = sram_q; d_err = 1'b0;
        end
    end
`endif
    wire unused_i;
    assign unused_i = &{1'b0, i_wdata, i_be};

    karudbg_axi #(.BASE_ADDR(32'h0), .WIN_AW(WIN_AW)) i_bridge (
        .clk(clk), .rst(rst), .allow_i(1'b1),
        .s_arid(up_imem_arid), .s_araddr(up_imem_araddr), .s_arlen(up_imem_arlen),
        .s_arsize(up_imem_arsize), .s_arburst(up_imem_arburst), .s_arprot(up_imem_arprot),
        .s_arvalid(up_imem_arvalid && im_sel), .s_arready(i_arready),
        .s_rid(i_rid), .s_rdata(i_rdata), .s_rresp(i_rresp), .s_rlast(i_rlast),
        .s_rvalid(i_rvalid), .s_rready(up_imem_rready && im_owner),
        .s_awid({`AXI_ID_W{1'b0}}), .s_awaddr(32'b0), .s_awlen(8'b0), .s_awsize(3'b0),
        .s_awburst(2'b0), .s_awprot(3'b0), .s_awvalid(1'b0), .s_awready(),
        .s_wdata(64'b0), .s_wstrb(8'b0), .s_wlast(1'b0), .s_wvalid(1'b0), .s_wready(),
        .s_bid(), .s_bresp(), .s_bvalid(), .s_bready(1'b0),
        .mem_req_o(i_req), .mem_write_o(i_write), .mem_addr_o(i_addr),
        .mem_wdata_o(i_wdata), .mem_be_o(i_be),
        .mem_rdata_i(i_rdata_mem), .mem_ready_i(i_ready), .mem_error_i(i_err));
    karudbg_axi #(.BASE_ADDR(32'h0), .WIN_AW(WIN_AW)) d_bridge (
        .clk(clk), .rst(rst), .allow_i(1'b1),
        .s_arid(up_dmem_arid), .s_araddr(up_dmem_araddr), .s_arlen(up_dmem_arlen),
        .s_arsize(up_dmem_arsize), .s_arburst(up_dmem_arburst), .s_arprot(up_dmem_arprot),
        .s_arvalid(up_dmem_arvalid && dr_sel), .s_arready(d_arready),
        .s_rid(d_rid), .s_rdata(d_rdata), .s_rresp(d_rresp), .s_rlast(d_rlast),
        .s_rvalid(d_rvalid), .s_rready(up_dmem_rready && dr_owner),
        .s_awid(up_dmem_awid), .s_awaddr(up_dmem_awaddr), .s_awlen(up_dmem_awlen),
        .s_awsize(up_dmem_awsize), .s_awburst(up_dmem_awburst), .s_awprot(up_dmem_awprot),
        .s_awvalid(up_dmem_awvalid && !dw_active && dw_sel), .s_awready(d_awready),
        .s_wdata(up_dmem_wdata), .s_wstrb(up_dmem_wstrb), .s_wlast(up_dmem_wlast),
        .s_wvalid(up_dmem_wvalid && dw_route_valid && dw_route), .s_wready(d_wready),
        .s_bid(d_bid), .s_bresp(d_bresp), .s_bvalid(d_bvalid),
        .s_bready(up_dmem_bready && dw_owner),
        .mem_req_o(d_req), .mem_write_o(d_write), .mem_addr_o(d_addr),
        .mem_wdata_o(d_wdata), .mem_be_o(d_be),
        .mem_rdata_i(d_rdata_mem), .mem_ready_i(d_ready), .mem_error_i(d_err));

    // synthesis translate_off
    // C9 shape: while a channel is owned by the island, nothing from the
    // external side reaches the core's response port, and island requests
    // never appear downstream.
    always @(posedge clk) begin
        if (!rst) begin
            if ((up_imem_arvalid && im_sel && dn_imem_arvalid) ||
                (up_dmem_arvalid && dr_sel && dn_dmem_arvalid) ||
                (up_dmem_awvalid && dw_sel && dn_dmem_awvalid))
                $fatal(1, "karudbg_island: island request leaked downstream");
            // External responses are consumed only for an outstanding
            // external transaction accepted in an earlier cycle.
            if ((dn_imem_rready && (!im_out || im_owner)) ||
                (dn_dmem_rready && (!dr_out || dr_owner)) ||
                (dn_dmem_bready && (!dw_active || dw_owner)))
                $fatal(1, "karudbg_island: external response accepted outside an external transaction");
            if ((up_imem_rvalid && im_owner && !i_rvalid) ||
                (up_dmem_rvalid && dr_owner && !d_rvalid) ||
                (up_dmem_bvalid && dw_owner && !d_bvalid))
                $fatal(1, "karudbg_island: island request completed by a non-island response");
        end
    end
    // synthesis translate_on
endmodule
