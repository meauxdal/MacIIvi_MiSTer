`timescale 1ns/1ps

module tb_sdram_transactions;
    localparam [25:0] CARD = 26'h0100000, RAM = 26'h0380000,
                      LEGACY = 26'h0180000, FLOPPY = 26'h0280000;
    localparam LINE_WORDS = 320, LINE_CLOCKS = 1859, REFRESH_LIMIT = 500;

    reg clk = 0;
    always #7.692 clk = ~clk;
    reg [2:0] phase = 0;
    reg [1:0] slot = 0;
    integer clocks = 0;
    always @(posedge clk) begin
        phase <= phase + 3'd1;
        if (phase == 7) slot <= slot + 2'd1;
        clocks <= clocks + 1;
    end

    reg init = 1;
    reg [25:0] addr = 0;
    reg [15:0] din = 0;
    reg [1:0] ds = 3;
    reg oe = 0, we = 0;
    wire sd_clk, sd_cs, sd_ras, sd_cas, sd_we;
    wire [12:0] sd_addr;
    wire [1:0] sd_ba, sd_dqm;
    wire [15:0] dq, dout;
    wire ram_ready, write_ready, dout_valid;
    wire [25:0] dout_addr;

    sdram dut (
        .clk_64(clk), .clk_8(!phase[2]), .init(init),
        .addr(addr), .din(din), .ds(ds), .oe(oe), .we(we),
        .dout(dout), .ram_ready(ram_ready), .write_ready(write_ready),
        .dout_addr(dout_addr), .dout_valid(dout_valid),
        .sd_clk(sd_clk), .sd_data(dq), .sd_addr(sd_addr), .sd_dqm(sd_dqm),
        .sd_ba(sd_ba), .sd_cs(sd_cs), .sd_ras(sd_ras), .sd_cas(sd_cas), .sd_we(sd_we)
    );

    // The fixture drives only the model after the controller tests finish.
    reg fixture = 0;
    reg [2:0] fixture_cmd = 3'b111;
    reg [12:0] fixture_addr = 0;
    wire [2:0] command = fixture ? fixture_cmd : {sd_ras, sd_cas, sd_we};
    wire chip = !fixture && sd_cs;
    sdram_model model (
        .clk(sd_clk), .cmd(command), .chip(chip),
        .bank(fixture ? 2'b01 : sd_ba), .addr(fixture ? fixture_addr : sd_addr),
        .dqm(fixture ? 2'b00 : sd_dqm), .dq(dq)
    );

    integer init_step [0:1];
    integer last_refresh [0:1];
    integer max_refresh_gap = 0;
    integer first_command = 0;
    bit refresh_guard;
    always @(posedge sd_clk) begin
        if (command === 3'b001) begin
            if (refresh_guard && clocks - last_refresh[chip] > max_refresh_gap)
                max_refresh_gap = clocks - last_refresh[chip];
            last_refresh[chip] = clocks;
        end
        if (refresh_guard &&
            (clocks - last_refresh[0] > REFRESH_LIMIT ||
             clocks - last_refresh[1] > REFRESH_LIMIT))
            $fatal(1, "Refresh gap exceeds %0d clocks", REFRESH_LIMIT);

        if (!fixture && init_step[chip] < 10 && command < 3'b111) begin
            case (init_step[chip])
                0: begin
                    if (command !== 3'b010 || sd_addr[10] !== 1'b1 || $realtime < 100000)
                        $fatal(1, "Invalid cold precharge at %0t", $realtime);
                    if (first_command == 0) first_command = clocks;
                end
                9: if (command !== 3'b000 || sd_addr !== 13'h220)
                    $fatal(1, "Invalid cold mode on chip %d", chip);
                default: if (command !== 3'b001)
                    $fatal(1, "Expected eight cold refreshes on chip %d", chip);
            endcase
            init_step[chip] = init_step[chip] + 1;
        end
    end

    task automatic tick;
        @(negedge clk);
        #0.001;
    endtask

    // Enter and leave each transaction at a slot boundary. Change write data
    // and strobes after ACTIVE to exercise the live inputs at CAS.
    task automatic transact(
        input bit write_op,
        input [25:0] target,
        input [15:0] expected,
        input [1:0] lanes,
        input bit borrow
    );
        integer reads_before, writes_before;
        begin
            if (phase != 0) $fatal(1, "Driver lost slot alignment");
            reads_before = model.reads;
            writes_before = model.writes;
            addr = target;
            oe = !write_op;
            we = write_op;
            tick();
            if (write_ready !== 1'b0 || (write_op && ram_ready !== 1'b0))
                $fatal(1, "Stale ready after ACTIVE at %h", target);
            if (borrow) addr = target ^ 26'h3000101;
            din = expected;
            ds = lanes;
            tick();
            if (write_ready !== 1'b0) $fatal(1, "Write completed before CAS");
            tick();
            if (write_op && (write_ready !== 1'b1 || sd_dqm !== ~lanes))
                $fatal(1, "Wrong write completion or mask at %h", target);
            repeat (4) begin
                if (!write_op && dout_valid && dout_addr == target)
                    $fatal(1, "Read marked complete before data at %h", target);
                tick();
            end
            if (!write_op) begin
                if (dout_valid !== 1'b1 || dout_addr !== target || dout !== expected)
                    $fatal(1, "READ %h got %h at %h, expected %h", target, dout, dout_addr, expected);
                if (ram_ready !== !borrow) $fatal(1, "Wrong live address qualification");
            end
            if (model.reads != reads_before + !write_op ||
                model.writes != writes_before + write_op)
                $fatal(1, "Missing or duplicated CAS at %h", target);
            tick();
        end
    endtask

    task automatic idle_slot;
        begin
            oe = 0;
            we = 0;
            repeat (8) tick();
        end
    endtask

    // Same ordered beat/deadline checks for single words and streamed words.
    localparam [25:0] LINE_BASE = CARD + 26'h0f8;
    integer line_start, beats;
    function automatic [15:0] pattern(input integer word_index);
        pattern = 16'h7a00 + word_index;
    endfunction

    task automatic begin_line;
        begin
            line_start = clocks;
            beats = 0;
        end
    endtask

    task automatic line_beat(input [15:0] data);
        begin
            if (beats >= LINE_WORDS || data !== pattern(beats))
                $fatal(1, "Bad line beat %0d: %h expected %h", beats, data, pattern(beats));
            beats = beats + 1;
        end
    endtask

    task automatic end_line(input integer words, input bit require_deadline);
        integer margin;
        begin
            if (beats != words) $fatal(1, "Line got %0d of %0d beats", beats, words);
            margin = LINE_CLOCKS - (clocks - line_start);
            if (require_deadline && margin < 0) $fatal(1, "Missed line deadline by %0d clocks", -margin);
            $display("Line: %0d beats in %0d clocks, margin %+0d clocks", beats, clocks - line_start, margin);
        end
    endtask

    integer k, rf0, rf1;
    initial begin
        // Quartus powers up the uninitialized phase registers to zero.
        dut.t = 0;
        init_step[0] = 0;
        init_step[1] = 0;
        addr = RAM;
        we = 1;
        repeat (40) tick();
        init = 0;
        repeat (1023 * 8) tick();
        if (init_step[0] != 10 || init_step[1] != 10 || model.writes != 0 ||
            model.refreshes[0] != 8 || model.refreshes[1] != 8)
            $fatal(1, "Incomplete cold init or request accepted during init");
        $display("Cold init: first command at clock %0d, eight refreshes per chip", first_command);

        // Identical address and data, opposite lanes, consecutive slots.
        transact(1, CARD, 16'hffff, 3, 0);
        transact(1, CARD, 16'ha5a5, 1, 0);
        transact(0, CARD, 16'hffa5, 0, 0);
        transact(1, CARD, 16'ha5a5, 2, 0);
        transact(0, CARD, 16'ha5a5, 0, 0);
        transact(1, CARD, 16'h0000, 2, 0);
        transact(1, CARD, 16'h0000, 1, 0);
        transact(0, CARD, 16'h0000, 0, 0);
        transact(1, CARD, 16'h5a5a, 1, 0);
        transact(1, CARD, 16'h5a5a, 2, 0);
        transact(0, CARD, 16'h5a5a, 0, 0);

        transact(1, CARD + 26'hff, 16'h1234, 3, 0);
        transact(1, CARD + 26'h100, 16'h5678, 3, 0);
        transact(1, 26'h0ffffff, 16'habcd, 3, 0);
        transact(1, 26'h1000000, 16'hef01, 3, 0);
        transact(1, 26'h1ffffff, 16'h2345, 3, 0);
        transact(1, 26'h2000000, 16'h6789, 3, 0);
        transact(0, CARD + 26'hff, 16'h1234, 0, 1);
        transact(0, CARD + 26'h100, 16'h5678, 0, 0);
        transact(0, 26'h0ffffff, 16'habcd, 0, 0);
        transact(0, 26'h1000000, 16'hef01, 0, 0);
        transact(0, 26'h1ffffff, 16'h2345, 0, 0);
        transact(0, 26'h2000000, 16'h6789, 0, 0);
        $display("Passed masked writes, immediate readback, address boundaries and borrowed PMMU read");

        // Three CPU slots and one extra slot, matching addrController.
        // On three of four extra slots serve download, legacy read, or
        // writable floppy. Leave the fourth available to refresh.
        while (slot != 2) idle_slot();
        idle_slot();
        last_refresh[0] = clocks;
        last_refresh[1] = clocks;
        refresh_guard = 1;
        for (k = 0; k < 32; k = k + 1) begin
            transact(1, RAM, 16'hc000 + k, 3, 0);
            transact(0, RAM, 16'hc000 + k, 0, 0);
            transact(1, RAM, 16'hd000 + k, 3, 0);
            if (slot != 2) $fatal(1, "Expected extra slot");
            case (k % 4)
                0: transact(1, LEGACY, 16'h1234, 3, 0);
                1: transact(0, LEGACY, 16'h1234, 0, 0);
                2: begin
                    if (k % 8 == 2) transact(1, FLOPPY, 16'hfedc, 3, 0);
                    else            transact(0, FLOPPY, 16'hfedc, 0, 0);
                end
                3: idle_slot();
            endcase
        end
        refresh_guard = 0;
        if (max_refresh_gap != 256) $fatal(1, "Unexpected mixed refresh gap %0d", max_refresh_gap);
        $display("Mixed slots: maximum per-chip refresh gap %0d clocks", max_refresh_gap);

        // Characterize baseline starvation when every extra slot is claimed.
        rf0 = model.refreshes[0];
        rf1 = model.refreshes[1];
        for (k = 0; k < 64; k = k + 1) begin
            if (slot == 2) transact(1, FLOPPY, 16'hfedc, 3, 0);
            else           transact(1, RAM, 16'hface, 3, 0);
        end
        if (model.refreshes[0] != rf0 || model.refreshes[1] != rf1)
            $fatal(1, "Baseline saturation changed; revisit refresh expectations");
        $display("Baseline saturation: no refresh in 512 clocks");

        for (k = 0; k < LINE_WORDS; k = k + 1)
            transact(1, LINE_BASE + k, pattern(k), 3, 0);
        begin_line();
        for (k = 0; k < LINE_WORDS; k = k + 1) begin
            transact(0, LINE_BASE + k, pattern(k), 0, 0);
            line_beat(dout);
        end
        end_line(LINE_WORDS, 0);

        // Exercise the model and checker with a real eight-beat pin stream.
        oe = 0;
        we = 0;
        fixture = 1;
        fixture_cmd = 3'b000;
        fixture_addr = 13'h223;
        tick();
        fixture_cmd = 3'b111;
        repeat (2) tick();
        begin_line();
        fixture_cmd = 3'b011;
        fixture_addr = 0;
        tick();
        fixture_cmd = 3'b111;
        tick();
        fixture_cmd = 3'b101;
        fixture_addr = 13'h4f8;
        tick();
        fixture_cmd = 3'b111;
        repeat (3) tick();
        repeat (8) begin
            line_beat(dq);
            tick();
        end
        if (dq !== 16'hzzzz) $fatal(1, "Unexpected ninth burst beat");
        end_line(8, 1);
        $display("PASS: SDRAM transactions and burst fixture");
        $finish;
    end

    initial begin
        repeat (20000) @(posedge clk);
        $fatal(1, "SDRAM bench watchdog");
    end
endmodule
