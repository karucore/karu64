// Receive check of the generated LiteEth cores, driven through karu_eth. The
// MAC sends a frame with a right FCS and this bench loops it back. When it
// flips one bit on the way, software must not get the frame and crc_errors
// must count it. The good frames in between must arrive whole. Covers the MII
// core and, with KARU_ETH_SGMII, the GMII core of the board builds.
`timescale 1ns/1ps
module tb_eth_rx_crc;
    reg clk=0, rst=1;
    always #6.667 clk=~clk;
    reg rd_req=0, wr_req=0;
    reg [31:0] rd_addr=0, wr_addr=0;
    reg [2:0] rd_size=3;
    reg [7:0] wr_strb=0;
    reg [63:0] wr_data=0;
    wire rd_done, wr_done, busy, eth_irq;
    wire [63:0] rd_data;
    integer flip=-1;        // bit of the frame that changes on the way, -1: none
    integer looped=0;       // frames that have passed the loop
`ifdef KARU_ETH_SGMII
    reg eth_clk125=0;
    always #4 eth_clk125=~eth_clk125;
    wire [7:0] gmii_tx_data;
    wire gmii_tx_en, gmii_tx_er;
    reg [7:0] gmii_rx_data=0;
    reg gmii_rx_dv=0;
    wire gmii_rx_er=0;
    integer n=0;            // bytes since the start of the preamble
    always @(posedge eth_clk125) begin
        n <= gmii_tx_en ? n+1 : 0;
        gmii_rx_dv <= gmii_tx_en;
        gmii_rx_data <= gmii_tx_data ^ (gmii_tx_en && flip>=0 && n==8+flip/8 ? 8'd1<<(flip%8) : 8'd0);
        if(gmii_rx_dv && !gmii_tx_en) looped <= looped+1;
    end
`endif
    karu_eth dut (.*);

    task automatic wr32(input [31:0] addr, input [31:0] data);
        begin
            @(negedge clk); wr_addr=addr; wr_data={data,data}; wr_strb=addr[2] ? 8'hf0 : 8'h0f; wr_req=1;
            @(negedge clk); wr_req=0; while(!wr_done) @(negedge clk);
        end
    endtask
    task automatic rd32(input [31:0] addr, output [31:0] data);
        begin
            @(negedge clk); rd_addr=addr; rd_size=2; rd_req=1;
            @(negedge clk); rd_req=0; while(!rd_done) @(negedge clk);
            data=addr[2] ? rd_data[63:32] : rd_data[31:0];
        end
    endtask
    function automatic [31:0] word_data(input integer i, input integer len);
        word_data=32'h9e3779b9*(i+1) ^ len;
    endfunction

    integer good=0, bad=0;
    task automatic frame(input integer len, input integer bit_no);
        integer first;
        reg [31:0] pending, slot, got, word, mask;
        begin
            for(integer i=0;i<len;i=i+4) wr32(32'h11011000+i,word_data(i,len));
            first=looped; flip=bit_no;
            wr32(32'h11001024,0); wr32(32'h11001028,len); wr32(32'h11001018,1);
            while(looped==first) @(negedge clk);
            repeat(200) @(negedge clk);
            rd32(32'h11001010,pending);
            if(bit_no>=0) begin
                if(pending[0]) $fatal(1,"%0d-byte frame with bit %0d flipped was delivered",len,bit_no);
                bad=bad+1;
            end else begin
                if(!pending[0]) $fatal(1,"good frame of %0d bytes is missing",len);
                rd32(32'h11001000,slot); rd32(32'h11001004,got);
                if(got!=len) $fatal(1,"good frame has length %0d, not %0d",got,len);
                for(integer i=0;i<len;i=i+4) begin
                    rd32(32'h11010000+slot*2048+i,word);
                    mask=len-i>=4 ? 32'hffffffff : (32'd1<<8*(len-i))-1;
                    if((word^word_data(i,len))&mask) $fatal(1,"good frame of %0d bytes differs at byte %0d",len,i);
                end
                wr32(32'h11001010,1);
                good=good+1;
            end
        end
    endtask

    reg [31:0] errors0, errors1;
    initial begin
        repeat(20) @(negedge clk); rst=0;
        repeat(1000) @(negedge clk);
        wr32(32'h11001010,1);
        rd32(32'h11001040,errors0);
        for(integer len=60;len<=1514;len=len<64 ? len+1 : len+725) begin
            frame(len,-1);
            frame(len,8*(len/2)+3);         // in the data
            frame(len,8*(len-1)+len%8);     // in the last data byte
            frame(len,8*len+len%32);        // in the FCS
        end
        frame(60,-1);
        rd32(32'h11001040,errors1);
        if(errors1-errors0!=bad) $fatal(1,"crc_errors counted %0d of %0d bad frames",errors1-errors0,bad);
        $display("[ETH-RX-CRC] ALL PASS: %0d good frames received, %0d bad frames dropped and counted",good,bad);
        $finish;
    end
    initial begin #20000000; $fatal(1,"Ethernet receive check timeout"); end
endmodule

`ifdef KARU_ETH_SGMII
module BUFG (input wire I, output wire O);
    assign O=I;
endmodule
`else
// flow/fpga/eth/eth_mii_loopback.v with a flipped bit
module eth_mii_loopback (
    input wire eth_clk,
    output wire mii_clocks_tx, mii_clocks_rx,
    input wire [3:0] mii_tx_data,
    input wire mii_tx_en,
    output reg [3:0] mii_rx_data=0,
    output reg mii_rx_dv=0,
    output wire mii_rx_er, mii_col, mii_crs
);
    assign mii_clocks_tx=eth_clk, mii_clocks_rx=eth_clk;
    assign mii_rx_er=0, mii_col=0, mii_crs=mii_tx_en;
    integer n=0;            // nibbles since the start of the preamble
    always @(posedge eth_clk) begin
        n <= mii_tx_en ? n+1 : 0;
        mii_rx_dv <= mii_tx_en;
        mii_rx_data <= mii_tx_data ^ (mii_tx_en && tb_eth_rx_crc.flip>=0 && n==16+tb_eth_rx_crc.flip/4
            ? 4'd1<<(tb_eth_rx_crc.flip%4) : 4'd0);
        if(mii_rx_dv && !mii_tx_en) tb_eth_rx_crc.looped <= tb_eth_rx_crc.looped+1;
    end
endmodule
`endif
