// The island's two memories, in each of their forms (dbg/karudbg_island.v):
// the model, the memories behind their boundary (TB_ISLAND_SYNC, with the
// ROM read from the image), and the same with the ROM module that
// flow/asic/island_rom.py writes from the image, its contents constant logic.
//
// The ROM holds a random image with gaps of zero words and a word at its
// last address. Fetches on the instruction port, reads on the data port and
// writes with random byte strobes run at the same time, with random gaps and
// random backpressure on the responses, and every response is compared with
// the bench's own copy of the image and of what it wrote. The two accesses
// that the island refuses, a fetch from the SRAM and a write to the ROM, are
// mixed in and must come back as SLVERR and change nothing. Addresses in
// neither memory are not the island's: it passes them on, which
// tb_island.sv covers, and nothing of this bench's traffic may leave it.
//
// Behind the boundary the bench also watches the ROM's one port: a read
// takes two clocks, three or four when the other port was first, never
// longer, the two ports never take the same word, and both orders of the
// two ports are seen.
//
// TB_ISLAND_NETLIST: the island is a synthesised netlist, which has no
// parameters (its image and its SRAM size, SRAM_WORDS here, were given to
// the synthesis) and no names inside for the watch on the ROM's port.
// SPDX-License-Identifier: BSD-2-Clause
`timescale 1ns/1ps
`include "karu_axi_defs.vh"
module tb_island_mem;
    parameter ROM_HEX = "";
    parameter integer SRAM_WORDS = 2048;
    localparam [31:0] ROM = 32'h0001_0000, SRAM = 32'h0002_0000;
    localparam integer ROM_WORDS = 8192;
    localparam integer IMAGE = 320;                 // words of the image before its last one
    localparam integer STABLE = 64, SCRATCH = 64;   // SRAM words read only, and written during reads
    reg clk = 0;
    always #5 clk = !clk;
    reg rst = 1;
    reg [3:0] iarid = 0, darid = 0, dawid = 0;
    reg [31:0] iaraddr = 0, daraddr = 0, dawaddr = 0;
    reg iarvalid = 0, darvalid = 0, dawvalid = 0, dwvalid = 0;
    reg [63:0] dwdata = 0;
    reg [7:0] dwstrb = 8'hff;
    wire iarready, darready, dawready, dwready;
    wire [3:0] irid, drid, dbid;
    wire [63:0] irdata, drdata;
    wire [1:0] irresp, drresp, dbresp;
    wire irlast, irvalid, drlast, drvalid, dbvalid;
    wire xiarvalid, xdarvalid, xdawvalid, xdwvalid, xirready, xdrready, xdbready;
    reg irready = 1, drready = 1, dbready = 1;
    integer checks = 0, bp = 0, bp_seed = 7;
    always @(negedge clk) begin
        if (bp != 0) begin
            irready = $random(bp_seed) & 1; drready = $random(bp_seed) & 1; dbready = $random(bp_seed) & 1;
        end else begin
            irready = 1; drready = 1; dbready = 1;
        end
    end

`ifdef TB_ISLAND_NETLIST
    karudbg_island dut (
`else
    karudbg_island #(.SRAM_END(SRAM + 8 * SRAM_WORDS), .ROM_HEX(ROM_HEX)) dut (
`endif
        .clk(clk), .rst(rst),
        .up_imem_arid(iarid), .up_imem_araddr(iaraddr), .up_imem_arlen(8'd0), .up_imem_arsize(3'd3),
        .up_imem_arburst(2'd1), .up_imem_arprot(3'd4), .up_imem_arvalid(iarvalid), .up_imem_arready(iarready),
        .up_imem_rid(irid), .up_imem_rdata(irdata), .up_imem_rresp(irresp), .up_imem_rlast(irlast),
        .up_imem_rvalid(irvalid), .up_imem_rready(irready),
        .dn_imem_arid(), .dn_imem_araddr(), .dn_imem_arlen(), .dn_imem_arsize(),
        .dn_imem_arburst(), .dn_imem_arprot(), .dn_imem_arvalid(xiarvalid),
        .dn_imem_arready(1'b1), .dn_imem_rid(4'd0), .dn_imem_rdata(64'b0), .dn_imem_rresp(2'b0),
        .dn_imem_rlast(1'b1), .dn_imem_rvalid(1'b0), .dn_imem_rready(xirready),
        .up_dmem_arid(darid), .up_dmem_araddr(daraddr), .up_dmem_arlen(8'd0), .up_dmem_arsize(3'd3),
        .up_dmem_arburst(2'd1), .up_dmem_arprot(3'd0), .up_dmem_arvalid(darvalid), .up_dmem_arready(darready),
        .up_dmem_rid(drid), .up_dmem_rdata(drdata), .up_dmem_rresp(drresp), .up_dmem_rlast(drlast),
        .up_dmem_rvalid(drvalid), .up_dmem_rready(drready),
        .up_dmem_awid(dawid), .up_dmem_awaddr(dawaddr), .up_dmem_awlen(8'd0), .up_dmem_awsize(3'd3),
        .up_dmem_awburst(2'd1), .up_dmem_awprot(3'd0), .up_dmem_awvalid(dawvalid), .up_dmem_awready(dawready),
        .up_dmem_wdata(dwdata), .up_dmem_wstrb(dwstrb), .up_dmem_wlast(1'b1), .up_dmem_wvalid(dwvalid),
        .up_dmem_wready(dwready), .up_dmem_bid(dbid), .up_dmem_bresp(dbresp), .up_dmem_bvalid(dbvalid),
        .up_dmem_bready(dbready),
        .dn_dmem_arid(), .dn_dmem_araddr(), .dn_dmem_arlen(), .dn_dmem_arsize(),
        .dn_dmem_arburst(), .dn_dmem_arprot(), .dn_dmem_arvalid(xdarvalid),
        .dn_dmem_arready(1'b1), .dn_dmem_rid(4'd0), .dn_dmem_rdata(64'b0), .dn_dmem_rresp(2'b0),
        .dn_dmem_rlast(1'b1), .dn_dmem_rvalid(1'b0), .dn_dmem_rready(xdrready),
        .dn_dmem_awid(), .dn_dmem_awaddr(), .dn_dmem_awlen(), .dn_dmem_awsize(),
        .dn_dmem_awburst(), .dn_dmem_awprot(), .dn_dmem_awvalid(xdawvalid),
        .dn_dmem_awready(1'b1), .dn_dmem_wdata(), .dn_dmem_wstrb(), .dn_dmem_wlast(),
        .dn_dmem_wvalid(xdwvalid), .dn_dmem_wready(1'b1), .dn_dmem_bid(4'd0), .dn_dmem_bresp(2'b0),
        .dn_dmem_bvalid(1'b0), .dn_dmem_bready(xdbready));

    task check(input bit c, input string what);
        begin checks = checks + 1; if (!c) $fatal(1, "island memory check %0d: %s", checks, what); end
    endtask

    // ---- the bench's copy of both memories ----
    reg [63:0] ref_rom [0:ROM_WORDS-1];
    reg [63:0] ref_sram [0:SRAM_WORDS-1];
    integer n;
    initial begin
        for (n = 0; n < ROM_WORDS; n = n + 1) ref_rom[n] = 64'b0;
        if (ROM_HEX == "") $fatal(1, "ROM_HEX required");
        $readmemh(ROM_HEX, ref_rom);
    end

    // Nothing of this bench's traffic belongs downstream.
    integer leaked = 0;
    always @(posedge clk) if (!rst && (xiarvalid || xdarvalid || xdawvalid || xdwvalid)) leaked = leaked + 1;

    // ---- core-side monitors and master tasks, one user each ----
    integer ir_beats = 0, dr_beats = 0, db_beats = 0;
    reg [63:0] ir_last, dr_last;
    reg [1:0] ir_resp, dr_resp, db_resp;
    always @(posedge clk) if (!rst) begin
        if (irvalid && irready) begin ir_beats = ir_beats + 1; ir_last = irdata; ir_resp = irresp; end
        if (drvalid && drready) begin dr_beats = dr_beats + 1; dr_last = drdata; dr_resp = drresp; end
        if (dbvalid && dbready) begin db_beats = db_beats + 1; db_resp = dbresp; end
    end
    task iread(input [31:0] a, input integer skew, output [63:0] d, output [1:0] r);
        integer t, b0;
        begin
            repeat (skew) @(negedge clk);
            b0 = ir_beats;
            iarvalid = 1; iaraddr = a; iarid = iarid + 1;
            t = 0; do begin @(posedge clk); t = t + 1; end while (!iarready && t < 50);
            @(negedge clk); iarvalid = 0;
            t = 0; while (ir_beats == b0 && t < 200) begin @(negedge clk); t = t + 1; end
            check(ir_beats == b0 + 1, $sformatf("fetch at %h: one response beat (%0d)", a, ir_beats - b0));
            d = ir_last; r = ir_resp;
        end
    endtask
    task dread(input [31:0] a, input integer skew, output [63:0] d, output [1:0] r);
        integer t, b0;
        begin
            repeat (skew) @(negedge clk);
            b0 = dr_beats;
            darvalid = 1; daraddr = a; darid = darid + 1;
            t = 0; do begin @(posedge clk); t = t + 1; end while (!darready && t < 50);
            @(negedge clk); darvalid = 0;
            t = 0; while (dr_beats == b0 && t < 200) begin @(negedge clk); t = t + 1; end
            check(dr_beats == b0 + 1, $sformatf("read at %h: one response beat (%0d)", a, dr_beats - b0));
            d = dr_last; r = dr_resp;
        end
    endtask
    task dwrite(input [31:0] a, input [63:0] v, input [7:0] strb, input integer skew, output [1:0] r);
        integer t, u, b0;
        begin
            repeat (skew) @(negedge clk);
            b0 = db_beats;
            dawvalid = 1; dawaddr = a; dwvalid = 1; dwdata = v; dwstrb = strb; dawid = dawid + 1;
            fork
                begin
                    t = 0; do begin @(posedge clk); t = t + 1; end while (!dawready && t < 50);
                    @(negedge clk); dawvalid = 0;
                end
                begin
                    u = 0; do begin @(posedge clk); u = u + 1; end while (!dwready && u < 50);
                    @(negedge clk); dwvalid = 0;
                end
            join
            t = 0; while (db_beats == b0 && t < 200) begin @(negedge clk); t = t + 1; end
            check(db_beats == b0 + 1, $sformatf("write at %h: one response beat (%0d)", a, db_beats - b0));
            r = db_resp;
        end
    endtask

    // A ROM word for a read: mostly inside the image, sometimes anywhere,
    // sometimes the last word.
    function integer rom_word(input integer rnd);
        begin
            if ((rnd & 15) == 0) rom_word = ROM_WORDS - 1;
            else if ((rnd & 15) == 1) rom_word = (rnd >> 4) & (ROM_WORDS - 1);
            else rom_word = ((rnd >> 4) & 32'h7fff_ffff) % IMAGE;
        end
    endfunction

`ifdef TB_ISLAND_SYNC
    // ---- the ROM's one port ----
    integer i_run = 0, d_run = 0, i_max = 0, d_max = 0, i_reads = 0, d_reads = 0;
    integer both = 0, i_after_d = 0, d_after_i = 0, alone = 0;
    always @(posedge clk) if (!rst) begin
        if (dut.i_rom_req && dut.d_rom_req) both = both + 1;
        if (dut.i_rom_req && dut.i_ready && dut.d_rom_req && dut.d_ready)
            $fatal(1, "island memory: both ports took one ROM word");
        if (dut.i_rom_req) begin
            i_run = i_run + 1;
            if (dut.i_ready) begin
                if (i_run < 2) $fatal(1, "island memory: a fetch was answered in the clock of its address");
                if (i_run > 4) $fatal(1, "island memory: a fetch waited %0d clocks for the ROM", i_run);
                if (i_run > i_max) i_max = i_run;
                if (i_run == 2) alone = alone + 1; else i_after_d = i_after_d + 1;
                i_reads = i_reads + 1; i_run = 0;
            end
        end else i_run = 0;
        if (dut.d_rom_req) begin
            d_run = d_run + 1;
            if (dut.d_ready) begin
                if (d_run < 2) $fatal(1, "island memory: a ROM read was answered in the clock of its address");
                if (d_run > 3) $fatal(1, "island memory: a ROM read waited %0d clocks", d_run);
                if (d_run > d_max) d_max = d_run;
                if (d_run == 3) d_after_i = d_after_i + 1;
                d_reads = d_reads + 1; d_run = 0;
            end
        end else d_run = 0;
        // an SRAM read: the address, then the data
        if (dut.d_sram_rd && dut.d_ready && !dut.sram_ph)
            $fatal(1, "island memory: an SRAM read was answered in the clock of its address");
    end
`endif

    reg [63:0] d, di, dd;
    reg [1:0] r, ri, rd, rw;
    integer si, sd, sw, k, word, errors_i, errors_w;
    reg [63:0] v;
    reg [7:0] strb;
    integer b;
    initial begin
        repeat (3) @(negedge clk); rst = 0;
        // ---- fill the SRAM words that are read later, with fetches going on ----
        si = 11; sw = 22;
        fork
            for (k = 0; k < STABLE + SCRATCH; k = k + 1) begin
                v = {$random(sw), $random(sw)};
                dwrite(SRAM + 8 * k, v, 8'hff, 0, rw);
                check(rw == 0, "SRAM write OKAY");
                ref_sram[k] = v;
            end
            for (integer j = 0; j < 100; j = j + 1) begin
                word = rom_word($random(si));
                iread(ROM + 8 * word, $random(si) & 1, di, ri);
                check(ri == 0 && di === ref_rom[word], $sformatf("fetch of ROM word %0d: got %h, the image has %h", word, di, ref_rom[word]));
            end
        join
        dwrite(SRAM + 8 * (SRAM_WORDS - 1), 64'hfeed_0000_0000_2047, 8'hff, 0, rw);
        check(rw == 0, "write of the last SRAM word");
        ref_sram[SRAM_WORDS - 1] = 64'hfeed_0000_0000_2047;
        dread(SRAM + 8 * (SRAM_WORDS - 1), 0, d, r);
        check(r == 0 && d === 64'hfeed_0000_0000_2047, $sformatf("the last SRAM word reads back (%h)", d));
        dread(SRAM, 0, d, r);
        check(r == 0 && d === ref_sram[0], "the first SRAM word is not the last one");
        iread(ROM + 8 * (ROM_WORDS - 1), 0, d, r);
        check(r == 0 && d === ref_rom[ROM_WORDS - 1] && d != 0, $sformatf("the last ROM word (%h)", d));
        dread(ROM, 0, d, r);
        check(r == 0 && d === ref_rom[0] && d != 0, $sformatf("the first ROM word on the data port (%h)", d));

        // ---- both ports ask for the ROM in the same clock ----
        for (k = 0; k < 16; k = k + 1) begin
            fork
                iread(ROM + 8 * k, 0, di, ri);
                dread(ROM + 8 * (k + 100), 0, dd, rd);
            join
            check(ri == 0 && di === ref_rom[k], $sformatf("fetch with a read beside it: word %0d, got %h", k, di));
            check(rd == 0 && dd === ref_rom[k + 100], $sformatf("read with a fetch beside it: word %0d, got %h", k + 100, dd));
        end

        // ---- everything at once, twice: without and with backpressure ----
        errors_i = 0; errors_w = 0;
        for (b = 0; b < 2; b = b + 1) begin
            bp = b; si = 31 + b; sd = 41 + b; sw = 51 + b;
            fork
                begin : fetches
                    integer j, w, sel;
                    for (j = 0; j < 400; j = j + 1) begin
                        sel = $random(si) & 15;
                        if (sel == 0) begin
                            iread(SRAM + 8 * ($random(si) & 63), $random(si) & 3, di, ri);
                            check(ri == 2'b10, "a fetch from the SRAM is SLVERR");
                            errors_i = errors_i + 1;
                        end else begin
                            w = rom_word($random(si));
                            iread(ROM + 8 * w, $random(si) & 3, di, ri);
                            check(ri == 0 && di === ref_rom[w],
                                  $sformatf("fetch of ROM word %0d: got %h, the image has %h", w, di, ref_rom[w]));
                        end
                    end
                end
                begin : reads
                    integer j, w, sel;
                    for (j = 0; j < 400; j = j + 1) begin
                        sel = $random(sd) & 15;
                        if (sel < 8) begin
                            w = rom_word($random(sd));
                            dread(ROM + 8 * w, $random(sd) & 3, dd, rd);
                            check(rd == 0 && dd === ref_rom[w],
                                  $sformatf("read of ROM word %0d: got %h, the image has %h", w, dd, ref_rom[w]));
                        end else begin
                            w = $random(sd) & (STABLE - 1);
                            dread(SRAM + 8 * w, $random(sd) & 3, dd, rd);
                            check(rd == 0 && dd === ref_sram[w],
                                  $sformatf("read of SRAM word %0d: got %h, written %h", w, dd, ref_sram[w]));
                        end
                    end
                end
                begin : writes
                    integer j, w, sel, q;
                    reg [63:0] wv;
                    reg [7:0] ws;
                    reg [1:0] wr;
                    for (j = 0; j < 300; j = j + 1) begin
                        sel = $random(sw) & 15;
                        wv = {$random(sw), $random(sw)};
                        ws = $random(sw);
                        if (sel == 0) begin
                            dwrite(ROM + 8 * ($random(sw) & 63), wv, ws, $random(sw) & 3, wr);
                            check(wr == 2'b10, "a write to the ROM is SLVERR");
                            errors_w = errors_w + 1;
                        end else begin
                            w = STABLE + ($random(sw) & (SCRATCH - 1));
                            dwrite(SRAM + 8 * w, wv, ws, $random(sw) & 3, wr);
                            check(wr == 0, "SRAM write OKAY");
                            for (q = 0; q < 8; q = q + 1) if (ws[q]) ref_sram[w][8*q +: 8] = wv[8*q +: 8];
                        end
                    end
                end
            join
            // what the strobes left in the written words
            bp = 0; @(negedge clk);
            for (k = STABLE; k < STABLE + SCRATCH; k = k + 1) begin
                dread(SRAM + 8 * k, 0, d, r);
                check(r == 0 && d === ref_sram[k],
                      $sformatf("SRAM word %0d after byte writes: got %h, expected %h", k, d, ref_sram[k]));
            end
        end
        // the refused writes changed nothing, and the image is as it was
        for (k = 0; k < 64; k = k + 1) begin
            dread(ROM + 8 * k, 0, d, r);
            check(r == 0 && d === ref_rom[k], $sformatf("ROM word %0d after the refused writes (%h)", k, d));
        end
        for (k = 0; k < STABLE; k = k + 1) begin
            dread(SRAM + 8 * k, 0, d, r);
            check(r == 0 && d === ref_sram[k], $sformatf("SRAM word %0d was not written again (%h)", k, d));
        end
        // ---- a reset with a ROM read on its way; the memories work after it ----
        for (k = 0; k < 4; k = k + 1) begin
            @(negedge clk); iarvalid = 1; iaraddr = ROM + 8 * k; darvalid = 1; daraddr = (k & 1) ? ROM + 16 : SRAM + 8;
            repeat (2 + k) @(negedge clk);
            iarvalid = 0; darvalid = 0; rst = 1;
            repeat (2) @(negedge clk); rst = 0;
            fork
                iread(ROM + 8 * (k + 5), 0, di, ri);
                dread(ROM + 8 * (k + 9), 0, dd, rd);
            join
            check(ri == 0 && di === ref_rom[k + 5] && rd == 0 && dd === ref_rom[k + 9], "ROM reads after a reset");
            dread(SRAM + 8, 0, d, r);
            check(r == 0 && d === ref_sram[1], "the SRAM keeps its contents across a reset");
        end
        check(leaked == 0, $sformatf("no request left the island (%0d)", leaked));
        check(errors_i > 10 && errors_w > 10, $sformatf("refused accesses were tried (%0d, %0d)", errors_i, errors_w));
`ifdef TB_ISLAND_SYNC
        check(both > 20 && i_after_d > 10 && d_after_i > 10 && alone > 100,
              $sformatf("the ROM port was shared in both orders (%0d, %0d, %0d, %0d)", both, i_after_d, d_after_i, alone));
        check(i_max == 4 && d_max == 3, $sformatf("longest waits for the ROM: %0d and %0d clocks", i_max, d_max));
        $display("ROM port: %0d fetches (%0d alone, %0d behind a read), %0d reads (%0d behind a fetch), longest %0d and %0d clocks",
                 i_reads, alone, i_after_d, d_reads, d_after_i, i_max, d_max);
`endif
        $display("karudbg island memories: PASS (%0d checks)", checks);
        $finish;
    end
    initial begin #20000000; $fatal(1, "island memory timeout"); end
endmodule
