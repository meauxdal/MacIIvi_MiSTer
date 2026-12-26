module iivi_floppy #(
    parameter ENABLE_MOOF = 1,
    parameter WRITE_QUIET_BITS = 24
) (
    input clk,
    input fclk_en,
    input media_reset_n,
    input mac_reset_n,
    input swim_reset_n,
    input swim_sel,
    input swim_rw,
    input [3:0] swim_rs,
    input [7:0] swim_wdata,
    output [7:0] swim_rdata,
    input head_sel,
    output motor,
    output eject,

    input legacy_download,
    input legacy_in,
    input legacy_ds,
    input legacy_mfm,
    input legacy_hd,
    input legacy_dc42,
    input legacy_tags,
    input [22:0] legacy_moof_bytes,
    input [7:0] legacy_moof_ticks,

    input img_mounted,
    input [63:0] img_size,
    input img_readonly,
    input write_enable,
    output [31:0] sd_lba,
    output sd_rd,
    output sd_wr,
    input sd_ack,
    input [7:0] sd_buff_addr,
    input [15:0] sd_buff_dout,
    input sd_buff_wr,
    output [15:0] sd_buff_din,

    output mem_req,
    output mem_we,
    output [23:0] mem_addr,
    output [15:0] mem_wdata,
    input [15:0] mem_rdata,
    input mem_ack
);
    localparam [23:0] BASE = 24'h180000;

    reg legacy_selected, legacy_download_d;
    wire legacy_start = legacy_download && !legacy_download_d;
    always @(posedge clk) begin
        if (!media_reset_n) begin
            legacy_selected <= 0;
            legacy_download_d <= 0;
        end else begin
            legacy_download_d <= legacy_download;
            if (legacy_start) legacy_selected <= 1;
            else if (img_mounted && img_size != 0) legacy_selected <= 0;
        end
    end

    wire block_in, block_ds, block_800k, block_tags, block_mfm, block_hd;
    wire block_ro, block_loading, block_dc42;
    wire [22:0] block_moof_bytes, block_moof_period;
    wire [13:0] file_blks;
    wire [5:0] hdr_addr;
    wire [15:0] hdr_data;
    wire [31:0] rd_lba, wr_lba;
    wire block_mount = img_mounted || legacy_start;
    wire [22:0] moof_bytes = !ENABLE_MOOF ? 23'd0 :
                             legacy_selected ? legacy_moof_bytes : block_moof_bytes;
    wire [22:0] legacy_period = legacy_moof_ticks * 23'd19584;
    wire [22:0] moof_period = moof_bytes == 0 ? 23'd0 :
                              legacy_selected ? legacy_period : block_moof_period;
    wire disk_in = !legacy_download &&
                   (legacy_selected ? legacy_in && (ENABLE_MOOF || legacy_moof_bytes == 0) : block_in);
    wire img_ds = legacy_selected ? legacy_ds || legacy_mfm : block_ds;
    wire img_800k = legacy_selected ? legacy_ds && !legacy_mfm : block_800k;
    wire img_tags = legacy_selected ? legacy_tags : block_tags;
    wire img_mfm = legacy_selected ? legacy_mfm : block_mfm;
    wire img_hd = legacy_selected ? legacy_hd : block_hd;
    wire write_ok = !legacy_selected && !legacy_download && !block_ro;

    wire [3:0] ph_out, ph_oe;
    wire [3:0] ph = ph_out | ~ph_oe;
    wire enbl_n, sense, wrreq_n, wrdata;
    wire [7:0] sw_data;
    reg sw_seen;
    reg [7:0] sw_latch;
    always @(posedge clk) begin
        if (!swim_reset_n || !swim_sel) sw_seen <= 0;
        else if (fclk_en && !sw_seen) begin
            sw_seen <= 1;
            sw_latch <= sw_data;
        end
    end
    assign swim_rdata = sw_seen ? sw_latch : sw_data;

    se30_swim #(.VASP_RW(1)) swim (
        .clk(clk), .c16_en(fclk_en), .reset_n(swim_reset_n),
        .sel(swim_sel), .strobe(!sw_seen), .rs(swim_rs), .bus_rw(swim_rw),
        .wdata(swim_wdata), .rdata(sw_data), .ph_out(ph_out), .ph_oe(ph_oe),
        .ph_in(ph), .enbl1_n(enbl_n), .enbl2_n(), .sense(sense),
        .wrdata(wrdata), .wrreq_n(wrreq_n), .hdsel(), .dbg(), .dbg_vread()
    );

    wire trk_valid, trk_side, trk_bit, trk_we, trk_wbit;
    wire [6:0] cyl, trk_cyl;
    wire [17:0] trk_addr, moof_cells, trk_cells, arc_start, arc_end;
    wire arc_done, arc_side, arc_whole;
    wire [15:0] drive_dbg;
    // Wait about half a second after recording. The image pipeline can still flush.
    reg drive_write_enabled = 0;
    reg [WRITE_QUIET_BITS-1:0] write_quiet = {WRITE_QUIET_BITS{1'b1}};
    always @(posedge clk) begin
        if (!media_reset_n) begin
            drive_write_enabled <= 0;
            write_quiet <= {WRITE_QUIET_BITS{1'b1}};
        end else if (trk_we) write_quiet <= 0;
        else if (!(&write_quiet)) write_quiet <= write_quiet + 1'b1;
        else drive_write_enabled <= write_enable;
    end

    assign motor = drive_dbg[15];
    se30_fdhd drive (
        .clk(clk), .c16_en(fclk_en), .reset_n(mac_reset_n), .enbl_n(enbl_n),
        .ph(ph), .sel(head_sel), .sense(sense), .disk_in(disk_in), .eject(eject),
        .cyl(cyl), .trk_cyl(trk_cyl), .trk_valid(trk_valid), .trk_addr(trk_addr),
        .trk_side(trk_side), .trk_bit(trk_bit), .moof_cells(moof_cells),
        .moof_period(moof_period), .hd(img_hd), .wprot(!write_ok || !drive_write_enabled),
        .wrreq_n(wrreq_n), .wrdata(wrdata), .trk_we(trk_we), .trk_wbit(trk_wbit),
        .trk_cells(trk_cells), .arc_done(arc_done), .arc_side(arc_side),
        .arc_start(arc_start), .arc_end(arc_end), .arc_whole(arc_whole), .dbg(drive_dbg)
    );

    wire ld_req, ld_ack, en_req, en_ack, de_ack, wr_req, wr_ack;
    wire [23:0] ld_addr, en_addr, wr_addr;
    wire [15:0] ld_data, en_data, wr_data;
    assign sd_lba = sd_wr ? wr_lba : rd_lba;
    se30_flp_loader #(.BASE(BASE), .ENABLE_MOOF(ENABLE_MOOF)) loader (
        .clk(clk), .reset_n(media_reset_n),
        .img_mounted(block_mount), .img_size(legacy_start ? 64'd0 : img_size),
        .img_readonly(img_readonly),
        .sd_lba(rd_lba), .sd_rd(sd_rd), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_dout(sd_buff_dout), .sd_buff_wr(sd_buff_wr),
        .mem_req(ld_req), .mem_addr(ld_addr), .mem_wdata(ld_data), .mem_ack(ld_ack),
        .eject(eject && !legacy_selected), .mac_reset_n(mac_reset_n),
        .disk_in(block_in), .img_ds(block_ds), .img_800k(block_800k),
        .img_tags(block_tags), .img_mfm(block_mfm), .img_hd(block_hd),
        .moof_bytes(block_moof_bytes), .moof_period(block_moof_period),
        .readonly(block_ro), .loading(block_loading),
        .hdr_addr(hdr_addr), .hdr_data(hdr_data), .is_dc42(block_dc42),
        .file_blks(file_blks), .dbg()
    );

    wire [18:0] dec_addr;
    wire dec_bit, enc_idle, enc_hold, ds_eff;
    wire cm_ready, cm_done, sector_req, moof_req, moof_commit;
    wire [11:0] cm_blk;
    wire [12:0] moof_lba;
    wire [23:0] sector_addr, moof_addr;
    wire [15:0] sector_data, moof_data;
    wire [23:0] file_en_addr = en_addr + (legacy_selected && legacy_dc42 ? 24'd42 : 24'd0);

    se30_flp_encoder #(.BASE(BASE), .ENABLE_MOOF(ENABLE_MOOF)) encoder (
        .clk(clk), .reset_n(media_reset_n), .disk_in(disk_in),
        .img_ds(ds_eff), .img_tags(img_tags), .img_800k(img_800k),
        .img_mfm(img_mfm), .img_hd(img_hd), .cyl(cyl), .trk_cyl(trk_cyl), .trk_valid(trk_valid),
        .trk_addr(trk_addr), .trk_side(trk_side), .trk_bit(trk_bit),
        .moof_bytes(moof_bytes), .moof_cells(moof_cells),
        .arc_done(arc_done), .moof_cancel(block_mount || block_loading || !write_ok),
        .moof_wr_req(moof_req), .moof_wr_addr(moof_addr), .moof_wr_data(moof_data),
        .moof_wr_ack(de_ack), .moof_commit(moof_commit), .moof_lba(moof_lba),
        .moof_ready(cm_ready), .trk_we(trk_we), .trk_wbit(trk_wbit),
        .hold(enc_hold), .dec_addr(dec_addr), .dec_bit(dec_bit), .enc_idle(enc_idle),
        .mem_req(en_req), .mem_addr(en_addr), .mem_rdata(en_data), .mem_ack(en_ack), .dbg()
    );

    se30_flp_decoder #(.BASE(BASE)) decoder (
        .clk(clk), .reset_n(media_reset_n), .disk_in(disk_in),
        .loading(block_loading), .write_ok(write_ok), .img_ds(img_ds),
        .img_800k(img_800k), .img_tags(img_tags), .img_mfm(img_mfm),
        .img_hd(img_hd), .ds_eff(ds_eff), .arc_done(arc_done && moof_bytes == 0),
        .arc_side(arc_side), .arc_start(arc_start), .arc_end(arc_end),
        .arc_whole(arc_whole), .trk_cells(trk_cells), .cyl(cyl),
        .dec_addr(dec_addr), .dec_bit(dec_bit), .enc_idle(enc_idle), .hold(enc_hold),
        .mem_req(sector_req), .mem_addr(sector_addr), .mem_wdata(sector_data),
        .mem_ack(de_ack), .cm_done(cm_done), .cm_blk(cm_blk), .cm_ready(cm_ready), .dbg()
    );

    se30_flp_sdwriter #(.BASE(BASE)) writer (
        .clk(clk), .reset_n(media_reset_n), .img_mounted(block_mount),
        .loading(block_loading), .write_ok(write_ok), .dc42(block_dc42),
        .img_tags(block_tags), .img_800k(block_800k), .file_blks(file_blks),
        .moof(moof_bytes != 0), .cm_done(moof_commit || cm_done),
        .cm_blk(moof_commit ? moof_lba : {1'b0, cm_blk}), .cm_ready(cm_ready),
        .flush_req(eject && !legacy_selected), .hdr_addr(hdr_addr), .hdr_data(hdr_data),
        .mem_req(wr_req), .mem_addr(wr_addr), .mem_rdata(wr_data), .mem_ack(wr_ack),
        .sd_lba(wr_lba), .sd_wr(sd_wr), .sd_ack(sd_ack),
        .sd_buff_addr(sd_buff_addr), .sd_buff_din(sd_buff_din), .busy(), .dbg()
    );

    se30_flp_dkmux disk_ram (
        .clk(clk), .reset_n(media_reset_n),
        .ld0_req(ld_req), .ld0_addr(ld_addr), .ld0_wdata(ld_data), .ld0_ack(ld_ack),
        .en0_req(en_req), .en0_addr(file_en_addr), .en0_rdata(en_data), .en0_ack(en_ack),
        .ld1_req(1'b0), .ld1_addr(24'd0), .ld1_wdata(16'd0), .ld1_ack(),
        .en1_req(1'b0), .en1_addr(24'd0), .en1_rdata(), .en1_ack(),
        .de0_req(moof_req || sector_req), .de0_addr(moof_req ? moof_addr : sector_addr),
        .de0_wdata(moof_req ? moof_data : sector_data), .de0_ack(de_ack),
        .wr0_req(wr_req), .wr0_addr(wr_addr), .wr0_rdata(wr_data), .wr0_ack(wr_ack),
        .de1_req(1'b0), .de1_addr(24'd0), .de1_wdata(16'd0), .de1_ack(),
        .wr1_req(1'b0), .wr1_addr(24'd0), .wr1_rdata(), .wr1_ack(),
        .dk_req(mem_req), .dk_we(mem_we), .dk_addr(mem_addr),
        .dk_wdata(mem_wdata), .dk_rdata(mem_rdata), .dk_ack(mem_ack)
    );
endmodule
