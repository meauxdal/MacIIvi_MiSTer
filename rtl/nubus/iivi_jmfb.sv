// IIvi 16-bit board bus to the IIfx 8*24's 32-bit slot port.
// clk_mem and clk_sys preserve the donor's synchronous 2:1 clock ratio.
module iivi_jmfb (
    input wire clk_sys, clk_mem, clk_vid_100, reset, hard_reset,
    input wire monitor_512,
    input wire rom_wr,
    input wire [14:0] rom_addr,
    input wire [15:0] rom_data,
    output wire rom_wait,

    input wire select, rw,
    input wire [23:0] addr,
    input wire [1:0] ds,
    input wire [15:0] din,
    output reg [15:0] dout,
    output wire ack_n, irq_n,
    output reg [15:0] ack_count,
    output wire [3:0] debug_state,

    output wire ce_pixel, vga_hs, vga_vs, vga_de, new_vmode,
    output wire [7:0] vga_r, vga_g, vga_b,
    output wire DDRAM_CLK, DDRAM_RD, DDRAM_WE,
    input wire DDRAM_BUSY, DDRAM_DOUT_READY,
    output wire [7:0] DDRAM_BURSTCNT, DDRAM_BE,
    output wire [28:0] DDRAM_ADDR,
    input wire [63:0] DDRAM_DOUT,
    output wire [63:0] DDRAM_DIN
);
    // boot1.rom is padded to 32 KiB. Main sends the even byte first in D7:0.
    wire first = rom_wr && rom_addr[14];
    reg second = 0;
    reg [12:0] saved_addr;
    reg [7:0] odd_byte;
    always @(posedge clk_sys) begin
        second <= first;
        if (first) begin
            saved_addr <= rom_addr[13:1];
            odd_byte <= rom_data[15:8];
        end
    end
    assign rom_wait = first || second;

    wire slot_ack, slot_nmrq;
    wire [31:0] slot_rdata;
    wire [3:0] slot_be = addr[1] ? {2'b00,ds} : {ds,2'b00};
    wire ctrl = addr[23:10] == 14'h0800;
    wire declrom = addr[23:16] == 8'hff;
    wire csr = ctrl && addr[9:2] == 0;
    wire irq_clear = ctrl && addr[9:2] == 8'h52 && !rw;
    // Control registers consume the low half only. Do not advance the
    // palette twice on a split longword. SWClrVInt also accepts byte +$148.
    wire skip = ctrl && !irq_clear && (!addr[1] || (addr[9] && !ds[0]));
    reg [15:0] csr_shadow;
    wire [15:0] write_data = csr ?
        {ds[1] ? din[15:8] : csr_shadow[15:8], ds[0] ? din[7:0] : csr_shadow[7:0]} : din;
    wire [15:0] read_data = declrom ?
        (addr[1] && ds[0] ? {8'hff,slot_rdata[7:0]} : 16'hffff) :
        (addr[1] ? slot_rdata[15:0] : slot_rdata[31:16]);

    // Convert the card's pulse to DTACK held through the end of AS.
    reg done;
    reg [26:0] key;
    wire [26:0] cycle_key = {addr,ds,rw};
    wire matched = done && key == cycle_key;
    wire active = select && |ds && !reset && !matched;
    wire slot_req = active && !skip;
    assign ack_n = !(select && matched);
    assign irq_n = !slot_nmrq;
    assign debug_state = {done,slot_req,slot_ack,skip};
    always @(posedge clk_sys) begin
        if (reset) begin
            done <= 0;
            ack_count <= 0;
            csr_shadow <= 0;
        end else if (!select) begin
            done <= 0;
        end else if (active && (skip || slot_ack)) begin
            done <= 1;
            key <= cycle_key;
            dout <= skip ? 16'd0 : read_data;
            ack_count <= ack_count + 1'b1;
            if (csr && !rw && !skip) csr_shadow <= write_data;
        end
    end

    wire vcpu_req, vcpu_we, vcpu_ack, vcpu_rvalid;
    wire vscan_rd_req, vscan_rd_ack, vscan_rd_valid;
    wire [16:0] vcpu_word_addr, vscan_word_addr;
    wire [7:0] vcpu_be;
    wire [3:0] vscan_burst_len;
    wire [63:0] vcpu_rdata, vcpu_wdata, vscan_rd_data;

    wire [2:0] sense = monitor_512 ? iifx_pkg::MON_12_512x384 : iifx_pkg::MON_13_640x480;
    nubus_jmfb_824 #(.DECLROM_HEX("")) card (
        .clk_40(clk_sys), .clk_80(clk_mem), .clk_vid_100, .reset,
        .cfg_monitor_sense(sense),
        .declrom_wr(first || second),
        .declrom_addr(second ? {saved_addr,1'b1} : {rom_addr[13:1],1'b0}),
        .declrom_wdata(second ? odd_byte : rom_data[7:0]),
        .slot_req, .slot_we(!rw), .slot_addr(addr), .slot_be,
        .slot_wdata({din,write_data}), .slot_rdata, .slot_ack, .slot_berr(), .slot_nmrq,
        .vcpu_req, .vcpu_we, .vcpu_word_addr, .vcpu_be, .vcpu_wdata,
        .vcpu_ack, .vcpu_rvalid, .vcpu_rdata,
        .vscan_rd_req, .vscan_word_addr, .vscan_burst_len, .vscan_rd_ack,
        .vscan_rd_valid, .vscan_rd_data,
        .ce_pixel, .vga_r, .vga_g, .vga_b, .vga_hs, .vga_vs, .vga_de, .new_vmode
    );

    iifx_ddram_arb memory (
        .clk_80(clk_mem), .reset(hard_reset), .soft_reset(reset),
        .DDRAM_CLK, .DDRAM_BUSY, .DDRAM_BURSTCNT, .DDRAM_ADDR,
        .DDRAM_DOUT, .DDRAM_DOUT_READY, .DDRAM_RD, .DDRAM_DIN, .DDRAM_BE, .DDRAM_WE,
        .vcpu_req, .vcpu_we, .vcpu_word_addr, .vcpu_be, .vcpu_wdata,
        .vcpu_ack, .vcpu_rvalid, .vcpu_rdata,
        .vscan_rd_req, .vscan_word_addr, .vscan_burst_len, .vscan_rd_ack,
        .vscan_rd_valid, .vscan_rd_data,
        .rom_wr_req(1'b0), .rom_wr_word_addr(16'd0), .rom_wr_be(8'd0),
        .rom_wr_data(64'd0), .rom_wr_ack(), .rom_rd_req(1'b0), .rom_line_addr(15'd0),
        .rom_rd_valid(), .rom_rd_beat(), .rom_rd_data(),
        .flp_req(1'b0), .flp_we(1'b0), .flp_word_addr(19'd0), .flp_be(8'd0),
        .flp_wdata(64'd0), .flp_ack(), .flp_rvalid(), .flp_rdata()
    );
endmodule
