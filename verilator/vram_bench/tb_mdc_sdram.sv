`timescale 1ns/1ps

module tb_mdc_sdram;
    reg clk_mem = 0, clk = 0;
    always #7.692 clk_mem = ~clk_mem;
    always @(posedge clk_mem) clk <= ~clk;
    reg reset = 1, init = 1;
    wire slot_disk, next_disk, clk8, memory_latch;

    addrController_top grid (
        .clk(clk), .clk8(clk8), .dioBusControl(slot_disk), .dioNextSlot(next_disk),
        .memoryLatch(memory_latch), ._cpuReset(!reset), ._cpuAS(1'b1),
        .cpuAddr(32'd0), ._cpuUDS(1'b1), ._cpuLDS(1'b1), ._cpuRW(1'b1),
        .ram_size_bytes(27'd4194304), .words_per_line(11'd0),
        .dskReadAddrInt(22'd0), .dskReadAddrExt(22'd0)
    );

    reg [31:0] bus_addr = 0;
    reg [15:0] bus_data = 0;
    reg [1:0] lanes = 0;
    reg rw = 1, as_n = 1, both_cards = 0, monitor_512 = 0;
    reg rom_wr = 0;
    reg [13:0] rom_addr = 0;
    reg [15:0] rom_data = 0;

    wire scan_valid, scan_urgent, scan_ready, scan_beat_valid, scan_done;
    wire [25:0] scan_addr;
    wire [15:0] scan_data, misses;
    wire [24:0] card_word, bram_addr, ref_scan_addr;
    wire [15:0] card_din, card_dout, cpu_data, ref_data, ref_din, ref_dout, ref_scan_data;
    wire [1:0] card_ds;
    wire card_rd, card_wr, card_complete, ack, ref_ack, ref_rd, ref_wr, ref_ready, ref_scan_rd;
    wire [23:0] rgb, ref_rgb;
    wire hs, vs, de, irq, ref_hs, ref_vs, ref_de, ref_irq;

    nubus_video_mdc824 #(.TOTAL_WORDS(262144), .SDRAM_VRAM(1)) card (
        .clk(clk), .reset(reset), .addr(bus_addr), .data_in(bus_data), .data_out(cpu_data),
        .uds_lds(lanes), .cpu_longword(1'b0), .rw_n(rw), .cpu_as_n(as_n), .select(!as_n),
        .ack_n(ack), .nmrq_n(irq), .vga_r(rgb[23:16]), .vga_g(rgb[15:8]), .vga_b(rgb[7:0]),
        .vga_hs(hs), .vga_vs(vs), .vga_blank(de),
        .vram_addr(card_word), .vram_dout(card_din), .vram_din(16'd0), .vram_ready(1'b0),
        .vram_scan_data(16'd0), .ext_rd(card_rd), .ext_wr(card_wr), .ext_ds(card_ds),
        .ext_din(card_dout), .ext_ready(memory_latch && card_complete),
        .clk_mem(clk_mem), .scan_reset(init), .scan_valid(scan_valid), .scan_urgent(scan_urgent),
        .scan_addr(scan_addr), .scan_ready(scan_ready), .scan_beat_valid(scan_beat_valid),
        .scan_data(scan_data), .scan_done(scan_done), .scan_misses(misses),
        .rom_wr(rom_wr), .rom_waddr(rom_addr), .rom_wdata(rom_data),
        .monitor_512(monitor_512), .overlay_en(1'b0), .monochrome(1'b0)
    );

    nubus_video_mdc824 #(.VRAM_WORDS(157696), .TOTAL_WORDS(262144)) reference_card (
        .clk(clk), .reset(reset), .addr(bus_addr), .data_in(bus_data), .data_out(ref_data),
        .uds_lds(lanes), .cpu_longword(1'b0), .rw_n(rw), .cpu_as_n(as_n),
        .select(!as_n && both_cards), .ack_n(ref_ack), .nmrq_n(ref_irq),
        .vga_r(ref_rgb[23:16]), .vga_g(ref_rgb[15:8]), .vga_b(ref_rgb[7:0]),
        .vga_hs(ref_hs), .vga_vs(ref_vs), .vga_blank(ref_de),
        .vram_addr(bram_addr), .vram_dout(ref_din), .vram_din(ref_dout),
        .vram_rd(ref_rd), .vram_wr(ref_wr), .vram_ready(ref_ready),
        .vram_scan_addr(ref_scan_addr), .vram_scan_rd(ref_scan_rd), .vram_scan_data(ref_scan_data),
        .ext_din(16'd0), .ext_ready(1'b0),
        .rom_wr(rom_wr), .rom_waddr(rom_addr), .rom_wdata(rom_data),
        .monitor_512(monitor_512), .overlay_en(1'b0), .monochrome(1'b0)
    );
    vram_ram #(.WORDS(157696)) bram (
        .clk(clk), .addr(bram_addr), .din(ref_din), .dout(ref_dout),
        .rd(ref_rd), .wr(ref_wr), .ready(ref_ready), .addr_b(ref_scan_addr),
        .rd_b(ref_scan_rd), .dout_b(ref_scan_data)
    );

    wire sd_clk, sd_cs, sd_we, sd_ras, sd_cas;
    wire [1:0] sd_dqm, sd_bank;
    wire [12:0] sd_addr;
    wire [15:0] dq, legacy_data;
    wire legacy_served, ram_ready, write_ready;
    reg traffic = 0;
    reg [1:0] disk_phase = 0;
    always @(posedge clk) if (slot_disk && memory_latch) disk_phase <= disk_phase + 2'd1;
    wire disk_write = slot_disk && !disk_phase[0];
    wire [25:0] legacy_addr = slot_disk ? 26'h0180000 : 26'h0380000;
    sdram #(.ENABLE_SCAN(1)) controller (
        .clk_64(clk_mem), .clk_8(clk8), .init(init),
        .reserve_slot(slot_disk), .reserve_next(next_disk),
        .legacy_served(legacy_served), .addr(legacy_addr), .din(16'hd15c), .ds(2'b11),
        .oe(traffic && !disk_write), .we(traffic && disk_write),
        .dout(legacy_data), .ram_ready(ram_ready), .write_ready(write_ready),
        .card_rd(card_rd), .card_wr(card_wr), .card_addr(26'h0100000 + card_word[17:0]),
        .card_din(card_din), .card_ds(card_ds), .card_dout(card_dout), .card_ready(card_complete),
        .scan_valid(scan_valid), .scan_urgent(scan_urgent), .scan_addr(scan_addr),
        .scan_ready(scan_ready), .scan_beat_valid(scan_beat_valid),
        .scan_data(scan_data), .scan_done(scan_done),
        .sd_clk(sd_clk), .sd_data(dq), .sd_addr(sd_addr), .sd_dqm(sd_dqm),
        .sd_ba(sd_bank), .sd_cs(sd_cs), .sd_we(sd_we), .sd_ras(sd_ras), .sd_cas(sd_cas)
    );
    sdram_model #(.PATTERN_FILL(1)) chip (
        .clk(sd_clk), .cmd({sd_ras, sd_cas, sd_we}), .chip(sd_cs),
        .bank(sd_bank), .addr(sd_addr), .dqm(sd_dqm), .dq(dq)
    );

    integer cycles = 0, last_refresh [0:1], max_refresh = 0;
    integer disk_reads = 0, disk_writes = 0, cpu_reads = 0, card_writes = 0;
    bit disk_initialized;
    always @(posedge clk_mem) begin
        cycles = cycles + 1;
        if (scan_valid && scan_ready) begin
            if (slot_disk || next_disk) $fatal(1, "Scan took a reserved disk slot");
            if (scan_addr < 26'h0100000 || scan_addr > 26'h013fff8 || scan_addr[2:0] != 0)
                $fatal(1, "Scan outside card reservation: %h", scan_addr);
        end
    end
    always @(posedge sd_clk) begin
        if ({sd_ras, sd_cas, sd_we} == 3'b001) begin
            if (traffic && cycles - last_refresh[sd_cs] > max_refresh)
                max_refresh = cycles - last_refresh[sd_cs];
            last_refresh[sd_cs] = cycles;
        end
        if (traffic && (cycles - last_refresh[0] > 500 || cycles - last_refresh[1] > 500))
            $fatal(1, "Refresh deadline exceeded");
    end
    always @(posedge clk) if (traffic && memory_latch) begin
        if (slot_disk) begin
            if (!legacy_served || (disk_write ? !write_ready : !ram_ready))
                $fatal(1, "Missed reserved disk slot");
            if (disk_write) begin
                disk_writes = disk_writes + 1;
                disk_initialized = 1;
            end else if (disk_initialized) begin
                if (legacy_data !== 16'hd15c) $fatal(1, "Disk read data %h", legacy_data);
                disk_reads = disk_reads + 1;
            end
        end else if (legacy_served) begin
            if (!ram_ready || legacy_data !== 0) $fatal(1, "Bad CPU legacy completion");
            cpu_reads = cpu_reads + 1;
        end else if (card_complete && card_wr) card_writes = card_writes + 1;
    end

    task automatic access(
        input bit rd, input [31:0] addr, input [15:0] data,
        input [1:0] ds, input [15:0] expected
    );
        integer wait_clocks;
        begin
            @(negedge clk);
            bus_addr = addr;
            bus_data = data;
            lanes = ds;
            rw = rd;
            as_n = 0;
            wait_clocks = 0;
            @(negedge clk);
            while (ack || (both_cards && ref_ack)) begin
                @(negedge clk);
                wait_clocks = wait_clocks + 1;
                if (wait_clocks > 150) $fatal(1, "NuBus access timeout %h", addr);
            end
            if (rd && cpu_data !== expected)
                $fatal(1, "NuBus read %h got %h expected %h", addr, cpu_data, expected);
            as_n = 1;
            @(negedge clk);
        end
    endtask

    task automatic wr(input [31:0] addr, input [15:0] data, input [1:0] ds);
        access(0, addr, data, ds, 0);
    endtask
    task automatic rd(input [31:0] addr, input [15:0] expected);
        access(1, addr, 0, 2'b11, expected);
    endtask

    localparam [31:0] REGS = 32'hfe200000;
    integer pixels, deadline_base, fmt, mon, row, col, stride;
    integer clipped_pixels = 0, complete_clock, min_margin = 5000, margin;
    bit line_ready_d, saw_irq;
    bit checking, clipping;
    wire line_ready = card.sdram_scan.line_buffer.line_ready;
    always @(posedge clk) begin
        line_ready_d <= line_ready;
        if (line_ready && !line_ready_d) complete_clock = cycles;
        if (checking && !clipping && card.sdram_scan.line_buffer.line_end &&
            card.sdram_scan.line_buffer.line_visible) begin
            if (!line_ready) $fatal(1, "Line %0d missed its deadline", card.sdram_scan.next_row);
            margin = cycles - complete_clock;
            if (margin < min_margin) min_margin = margin;
        end
    end
    always @(posedge clk) if (checking && card.clk_video_en) begin
        row = card.v_cnt;
        col = card.h_cnt;
        #0.002;
        if ({hs,vs,de,irq} !== {ref_hs,ref_vs,ref_de,ref_irq})
            $fatal(1, "Beam or VBL mismatch at %0d,%0d", col, row);
        if (!irq && row >= card.v_res - 1) saw_irq = 1;
        if (de && !clipping) begin
            if (rgb !== ref_rgb)
                $fatal(1, "Pixel mismatch at %0d,%0d: SDRAM %h BRAM %h", col, row, rgb, ref_rgb);
            pixels = pixels + 1;
        end
        if (de && clipping && (row != 0 || col >= 32) && rgb !== 0)
            $fatal(1, "Out-of-range pixel at %0d,%0d", col, row);
        if (de && clipping && row == 0 && col < 32 && rgb != 0)
            clipped_pixels = clipped_pixels + 1;
    end

    task automatic frame_start;
        begin
            @(negedge clk);
            while (card.v_cnt != 0 || card.h_cnt != 0) @(negedge clk);
        end
    endtask

    reg [15:0] rom [0:16383];
    integer fd, i, initial_writes;
    initial begin
        for (i = 0; i < 157696; i = i + 1) bram.mem[i] = chip.pattern(18'(i));
        fd = $fopen("releases/boot1.rom", "rb");
        if (fd == 0 || $fread(rom, fd) != 32768) $fatal(1, "MDC declaration ROM unavailable");
        $fclose(fd);
        for (i = 0; i < 16384; i = i + 1) begin
            @(negedge clk);
            rom_wr = 1;
            rom_addr = i[13:0];
            rom_data = rom[i];
            if (i == 8) init = 0;
        end
        @(negedge clk);
        rom_wr = 0;
        reset = 0;
        traffic = 1;
        rd(32'hfeff_fffe, {8'hff, rom[16383][7:0]});
        initial_writes = card_writes;
        wr(32'hfe0f4b00, 16'haaaa, 3);
        rd(32'hfe0f4b00, 16'hffff);
        wr(32'hfe074b00, 16'haaaa, 3);
        wr(32'hfe074b02, 16'h5555, 3);
        rd(32'hfe074b00, 16'haaaa);
        rd(32'hfe074b02, 16'h5555);
        wr(32'hee074b00, 16'hcc00, 2);
        wr(32'hfe074b01, 16'h00cc, 1);
        rd(32'hfe074b00, 16'hcccc);
        wr(32'hfe07fffe, 16'h69a5, 3);
        wr(32'hfe080000, 16'h0000, 3);
        rd(32'hfe080000, 16'hffff);
        rd(32'hfe07fffe, 16'h69a5);
        if (card_writes - initial_writes != 5) $fatal(1, "Lost or repeated card write");
        $display("PASS: declaration ROM, 512 KiB probe, posted and masked writes");

        for (mon = 0; mon < 2; mon = mon + 1)
            for (fmt = 0; fmt < 4; fmt = fmt + 1) begin
                @(negedge clk);
                reset = 1;
                monitor_512 = mon[0];
                repeat (4) @(negedge clk);
                reset = 0;
                both_cards = 1;
                stride = ((mon ? 512 : 640) >> (3 - fmt)) + 8;
                wr(REGS + 10, 16'd1, 3);
                wr(REGS + 14, stride / 4, 3);
                wr(REGS + 'h20a, fmt << 3, 1);
                wr(REGS + 'h202, 0, 3);
                wr(REGS + 'h206, 16'h00dd, 1);
                wr(REGS + 'h206, 16'h0033, 1);
                wr(REGS + 'h206, 16'h0066, 1);
                wr(REGS + 'h13e, 0, 1);
                wait (!irq);
                wr(REGS + 'h148, 0, 2);
                frame_start();
                pixels = 0;
                saw_irq = 0;
                deadline_base = misses;
                checking = 1;
                // Draw into a visible line before its fetch, with scanout active.
                wr(32'hfe000020 + 16 * stride, 16'h3c00, 2);
                wr(32'hfe000021 + 16 * stride, 16'h005a, 1);
                rd(32'hfe000020 + 16 * stride, 16'h3c5a);
                both_cards = 0;
                // Draw outside this frame's visible region during scanout.
                repeat (16) begin
                    wr(32'hfe07fff0, 16'h5ac3, 3);
                    rd(32'hfe07fff0, 16'h5ac3);
                    repeat (600) @(negedge clk);
                end
                frame_start();
                checking = 0;
                if (pixels != (mon ? 512*384 : 640*480) || misses != deadline_base || !saw_irq)
                    $fatal(1, "Frame %0d/%0d: pixels %0d missed lines %0d", mon, fmt, pixels, misses - deadline_base);
                $display("PASS: %0d x %0d at %0d bpp, %0d matching pixels, zero late lines",
                         mon ? 512 : 640, mon ? 384 : 480, 1 << fmt, pixels);
            end

        // Change geometry with an accepted burst, then fetch a line whose
        // first 32 bytes are present and whose suffix exceeds 512 KiB.
        wait (controller.scan_busy);
        both_cards = 1;
        wr(REGS + 10, 16'h3fff, 3);
        frame_start();
        clipping = 1;
        checking = 1;
        repeat (1600) @(negedge clk);
        checking = 0;
        if (clipped_pixels == 0) $fatal(1, "Clipping discarded the visible prefix");

        wr(REGS + 10, 16'd1, 3);
        wait (controller.scan_busy);
        @(negedge clk);
        reset = 1;
        repeat (4) @(negedge clk);
        reset = 0;
        wr(REGS + 10, 16'd1, 3);
        wr(REGS + 14, 16'd130, 3);
        wr(REGS + 'h20a, 16'h0018, 1);
        frame_start();
        clipping = 0;
        checking = 1;
        repeat (1600) @(negedge clk);
        checking = 0;
        if (disk_reads == 0 || disk_writes == 0 || cpu_reads == 0)
            $fatal(1, "Contention sources were idle");
        $display("PASS: mode change, clipping, reset with a burst in flight");
        $display("Contention: %0d CPU reads, %0d disk reads, %0d disk writes, max refresh %0d, min line margin %0d clocks",
                 cpu_reads, disk_reads, disk_writes, max_refresh, min_margin);
        $finish;
    end
    initial begin
        #500000000;
        $fatal(1, "MDC scan test watchdog");
    end
endmodule
