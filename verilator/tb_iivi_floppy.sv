`timescale 1ns/1ps

module tb_iivi_floppy #(parameter ENABLE_MOOF = 1);
    localparam [23:0] BASE = 24'h180000;
    localparam WORDS = 204800;
    localparam CELLS = 74558;
    reg clk = 0;
    always #5 clk = !clk;

    reg reset_n = 0;
    reg swim_sel = 0, swim_rw = 0;
    reg [3:0] swim_rs = 0;
    reg [7:0] swim_wdata = 0;
    wire [7:0] swim_rdata;
    reg [7:0] swim_sample;
    reg legacy_download = 0, legacy_in = 0, legacy_dc42 = 0;
    reg mounted = 0;
    reg host_readonly = 0, floppy_write = 0, expect_sd_write = 0;
    reg [63:0] size = 0;
    wire [31:0] sd_lba;
    wire sd_rd, sd_wr, mem_req, mem_we;
    reg sd_ack = 0, sd_buff_wr = 0, mem_ack = 0;
    reg [7:0] sd_addr = 0;
    reg [15:0] sd_data = 0, mem_rdata = 0;
    wire [15:0] mem_wdata;
    wire [23:0] mem_addr;

    iivi_floppy #(.ENABLE_MOOF(ENABLE_MOOF), .WRITE_QUIET_BITS(4)) uut (
        .clk(clk), .fclk_en(1'b1), .media_reset_n(reset_n),
        .mac_reset_n(reset_n), .swim_reset_n(reset_n),
        .swim_sel(swim_sel), .swim_rw(swim_rw), .swim_rs(swim_rs),
        .swim_wdata(swim_wdata), .swim_rdata(swim_rdata),
        .head_sel(1'b0), .motor(), .eject(),
        .legacy_download(legacy_download), .legacy_in(legacy_in),
        .legacy_ds(1'b0), .legacy_mfm(1'b0), .legacy_hd(1'b0),
        .legacy_dc42(legacy_dc42), .legacy_tags(1'b0),
        .legacy_moof_bytes(23'd0), .legacy_moof_ticks(8'd0),
        .img_mounted(mounted), .img_size(size), .img_readonly(host_readonly),
        .write_enable(floppy_write),
        .sd_lba(sd_lba), .sd_rd(sd_rd), .sd_wr(sd_wr), .sd_ack(sd_ack),
        .sd_buff_addr(sd_addr), .sd_buff_dout(sd_data), .sd_buff_wr(sd_buff_wr),
        .sd_buff_din(), .mem_req(mem_req), .mem_we(mem_we), .mem_addr(mem_addr),
        .mem_wdata(mem_wdata), .mem_rdata(mem_rdata), .mem_ack(mem_ack)
    );

    reg [15:0] disk [0:WORDS+255];
    reg [15:0] image [0:WORDS+255];
    reg baseline [0:CELLS-1];
    function automatic [15:0] payload(input integer index);
        payload = 16'h62a5 ^ index[15:0];
    endfunction

    always @(posedge clk) begin
        mem_ack <= mem_req;
        if (mem_req && !mem_ack) begin
            if (mem_addr < BASE || mem_addr >= BASE + WORDS + 256)
                $fatal(1, "unexpected disk RAM address %h", mem_addr);
            if (mem_we) disk[mem_addr - BASE] <= mem_wdata;
            else mem_rdata <= disk[mem_addr - BASE];
        end
        if (sd_wr && !expect_sd_write) $fatal(1, "unexpected SD write");
    end

    always begin : card
        integer word_index, start;
        @(negedge clk);
        if (sd_rd) begin
            start = sd_lba * 256;
            sd_ack = 1;
            sd_buff_wr = 1;
            for (word_index = 0; word_index < 256; word_index++) begin
                sd_addr = word_index[7:0];
                sd_data = {image[start + word_index][7:0], image[start + word_index][15:8]};
                @(negedge clk);
            end
            sd_buff_wr = 0;
            sd_ack = 0;
        end
    end

    task automatic block_mount(input [63:0] bytes);
        @(negedge clk);
        mounted = 1;
        size = bytes;
        @(negedge clk);
        mounted = 0;
    endtask

    task automatic prepare_image(input bit dc42);
        integer offset;
        offset = dc42 ? 42 : 0;
        for (integer i = 0; i < WORDS+256; i++) image[i] = 0;
        if (dc42) begin
            image[0] = 16'h0141;
            image[32] = 16'h0006;
            image[33] = 16'h4000;
            image[41] = 16'h0100;
        end
        for (integer i = 0; i < WORDS; i++) image[i + offset] = payload(i);
    endtask

    task automatic compare_track;
        wait (uut.trk_valid);
        for (integer i = 0; i < CELLS; i++)
            if (uut.encoder.tbuf[i] !== baseline[i])
                $fatal(1, "track differs at cell %d", i);
    endtask

    task automatic legacy_mount(input bit dc42);
        @(negedge clk);
        legacy_download = 1;
        legacy_in = 0;
        legacy_dc42 = dc42;
        repeat (5) @(negedge clk);
        if (uut.trk_valid || uut.disk_in) $fatal(1, "legacy replacement kept stale track");
        prepare_image(dc42);
        for (integer i = 0; i < WORDS+42; i++) disk[i] = image[i];
        legacy_download = 0;
        legacy_in = 1;
    endtask

    task automatic reg_access(input bit rw, input [3:0] regno, input [7:0] data);
        @(negedge clk);
        swim_rw = rw;
        swim_rs = regno;
        swim_wdata = data;
        swim_sel = 1;
        repeat (4) @(negedge clk);
        swim_sample = swim_rdata;
        swim_sel = 0;
    endtask

    initial begin
        repeat (5) @(negedge clk);
        reset_n = 1;
        reg_access(1, 13, 8'h00);
        reg_access(0, 15, 8'h40);
        reg_access(0, 15, 8'h00);
        reg_access(0, 15, 8'h40);
        reg_access(0, 15, 8'h40);
        if (!uut.swim.ism) $fatal(1, "VASP write did not enter ISM");
        reg_access(0, 7, 8'h04);
        if (uut.enbl_n) $fatal(1, "ISM select 10 did not select the internal drive");
        reg_access(1, 6, 8'hff);
        if (uut.enbl_n) $fatal(1, "ISM read decoded as mode clear");

        reg_access(1, 1, 0);
        reg_access(1, 7, 0);
        if (swim_sample[5] !== 0) $fatal(1, "disarmed Mark read flagged an error");
        reg_access(1, 2, 0);
        if (swim_sample !== 8'h00) $fatal(1, "disarmed Mark read set the Error register");
        reg_access(0, 7, 8'h08);
        reg_access(1, 1, 0);
        reg_access(1, 2, 0);
        if (swim_sample !== 8'h04) $fatal(1, "armed empty Mark read missed underrun");
        reg_access(0, 6, 8'h08);

        prepare_image(0);
        block_mount(409600);
        wait (uut.trk_valid);
        if (uut.drive.wprot !== 1'b1 || uut.write_ok !== 1'b1)
            $fatal(1, "default must protect the drive and leave the image writable");
        for (integer i = 0; i < WORDS; i++)
            if (disk[i] !== payload(i)) $fatal(1, "raw word %d", i);
        for (integer i = 0; i < CELLS; i++) begin
            baseline[i] = uut.encoder.tbuf[i];
            if (baseline[i] === 1'bx) $fatal(1, "raw track undefined at cell %d", i);
        end

        @(negedge clk);
        floppy_write = 1;
        @(negedge clk);
        if (uut.drive.wprot !== 1'b0) $fatal(1, "enable needed a remount");

        // Simulate recording cells across a switch to Off.
        force uut.trk_we = 1;
        floppy_write = 0;
        repeat (20) @(negedge clk);
        if (uut.drive.wprot !== 1'b0) $fatal(1, "protection cut off recording");
        release uut.trk_we;
        repeat (15) @(negedge clk);
        if (uut.drive.wprot !== 1'b0) $fatal(1, "quiet interval ended early");
        @(negedge clk);
        if (uut.drive.wprot !== 1'b1) $fatal(1, "disable needed a remount");
        if (uut.decoder.write_ok !== 1'b1 || uut.encoder.moof_cancel !== 1'b0)
            $fatal(1, "protection canceled image processing");

        // A completed recording may reach the SD writer after protection applies.
        expect_sd_write = 1;
        force uut.cm_blk = 12'd7;
        force uut.cm_done = 1;
        @(negedge clk);
        release uut.cm_done;
        release uut.cm_blk;
        wait (sd_wr);
        @(negedge clk);
        if (sd_lba !== 32'd7) $fatal(1, "wrong block %d written after disabling writes", sd_lba);
        sd_ack = 1;
        wait (!sd_wr);
        @(negedge clk);
        sd_ack = 0;
        expect_sd_write = 0;

        block_mount(0);
        wait (!uut.trk_valid);
        prepare_image(1);
        block_mount(409684);
        compare_track();
        for (integer i = 0; i < WORDS; i++)
            if (disk[i] !== payload(i)) $fatal(1, "DiskCopy word %d", i);

        @(negedge clk);
        floppy_write = 1;
        legacy_mount(0);
        compare_track();
        if (uut.drive.wprot !== 1'b1 || uut.write_ok !== 1'b0)
            $fatal(1, "legacy F1 disk was writable");
        legacy_mount(1);
        compare_track();

        host_readonly = 1;
        block_mount(409684);
        host_readonly = 0;
        wait (sd_rd);
        @(negedge clk);
        if (uut.drive.wprot !== 1'b1 || uut.write_ok !== 1'b0)
            $fatal(1, "host read-only flag was not latched");
        $display("PASS: raw and DC42 reads, VASP ISM, Mark underrun, live write protection and deferred SD write");
        $finish;
    end

    initial begin
        #40_000_000;
        $fatal(1, "floppy test deadline");
    end
endmodule
