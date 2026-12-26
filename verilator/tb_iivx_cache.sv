`timescale 1ns/1ps

module tb_iivx_cache;
    reg clk = 0, clk_bus = 0;
    always #2.5 clk_bus = ~clk_bus;
    always @(posedge clk_bus) clk <= ~clk;

    reg reset = 1, as_n = 1, read_cycle = 1, ciout_n = 1, overlay = 0;
    reg [31:0] addr = 0;
    reg [2:0] fc = 5;
    reg board_complete = 0;
    reg [31:0] board_rdata = 0, board_wdata = 0;
    reg [3:0] board_be = 0;
    wire hit;
    wire [31:0] data;

    iivx_cache dut (
        .clk(clk_bus), .reset(reset), .as_n(as_n), .addr(addr), .fc(fc),
        .read_cycle(read_cycle), .ciout_n(ciout_n), .overlay(overlay),
        .ram_size_bytes(27'h0800000), .hit(hit), .data(data),
        .board_complete(board_complete), .board_rdata(board_rdata),
        .board_wdata(board_wdata), .board_be(board_be)
    );

    reg [31:0] ram [0:16383];
    integer board_reads = 0, board_writes = 0;

    // The board model presents DSACK in time for an eight-clock memory
    // cycle. Extra clocks model a wait for an SDRAM slot.
    task automatic access(
        input [31:0] address,
        input bit rd,
        input [3:0] mask,
        input [31:0] wdata,
        input [31:0] source,
        input integer wait_states,
        input bit error,
        input integer expected_cycles,
        input [31:0] expected_data
    );
        integer cycle;
        reg [31:0] reply;
        bit fast, board_ack;
        @(posedge clk);
        #1 addr = address;
        read_cycle = rd;
        board_wdata = wdata;
        board_be = mask;
        board_rdata = source;
        @(negedge clk);
        as_n <= 0;
        @(posedge clk);
        #1 fast = hit;
        if (!fast && rd) board_reads++;
        if (!fast && !rd) board_writes++;
        cycle = 2;
        board_ack = 0;
        while (!board_ack && !(fast && cycle == 3)) begin
            if (!fast && cycle == 7 + wait_states) begin
                board_complete = !error;
                if (!rd && !error && address < 65536 && fc != 7)
                    for (integer lane = 0; lane < 4; lane++)
                        if (mask[lane]) ram[address[15:2]][8*lane +: 8] = wdata[8*lane +: 8];
            end
            @(negedge clk);
            board_ack = board_complete || (error && cycle == 7 + wait_states);
            @(posedge clk);
            #1 board_complete = 0;
            cycle++;
        end
        // S4 samples the answer, and AS rises at S5.
        @(negedge clk);
        reply = fast ? data : board_rdata;
        as_n <= 1;
        if (cycle != expected_cycles || (rd && !error && reply !== expected_data))
            $fatal(1, "%h: %0d clocks, data %h, expected %0d clocks and %h",
                   address, cycle, reply, expected_cycles, expected_data);
    endtask

    task automatic read_ram(input [31:0] address, input integer clocks);
        access(address, 1, 0, 0, ram[address[15:2]], 0, 0, clocks, ram[address[15:2]]);
    endtask

    initial begin
        for (integer i = 0; i < 16384; i++) ram[i] = 32'h12340000 | i;
        repeat (2) @(posedge clk);
        #1 reset = 0;
        // Cycles can still go to the board while the tags are being cleared.
        read_ram(0, 8);
        repeat (8192) @(posedge clk);
        read_ram(0, 8);
        read_ram(0, 3);
        read_ram(4, 8);
        read_ram(4, 3);
        read_ram(32'h8000, 8);
        read_ram(32'h8000, 3);
        read_ram(0, 8);

        access(32'h40801200, 1, 0, 0, 32'h4e714e75, 0, 0, 8, 32'h4e714e75);
        access(32'h40801200, 1, 0, 0, 0, 0, 0, 3, 32'h4e714e75);
        access(32'h40801200, 0, 4'b1111, 0, 0, 0, 0, 8, 0);
        access(32'h40801200, 1, 0, 0, 0, 0, 0, 3, 32'h4e714e75);

        access(1, 0, 4'b0100, 32'h00aa0000, 0, 0, 0, 8, 0);
        if (ram[0] !== 32'h12aa0000) $fatal(1, "byte write did not reach RAM");
        read_ram(0, 3);
        access(2, 0, 4'b0011, 32'h0000beef, 0, 0, 0, 8, 0);
        if (ram[0] !== 32'h12aabeef) $fatal(1, "word write did not reach RAM");
        read_ram(0, 3);
        access(0, 0, 4'b1111, 32'hfadecafe, 0, 0, 1, 8, 0);
        read_ram(0, 3);
        access(32'h8000, 0, 4'b1111, 32'hbeadfeed, 0, 2, 0, 10, 0);
        if (ram[8192] !== 32'hbeadfeed) $fatal(1, "missed write did not reach RAM");
        read_ram(0, 3);
        read_ram(32'h8000, 8);
        read_ram(32'h8000, 3);

        ciout_n = 0;
        read_ram(32'h8000, 8);
        read_ram(0, 8);
        ciout_n = 1;
        read_ram(32'h8000, 3);
        ciout_n = 0;
        access(32'h8000, 0, 4'b1111, 32'h00112233, 0, 0, 0, 8, 0);
        ciout_n = 1;
        read_ram(32'h8000, 8);
        read_ram(32'h8000, 3);

        access(32'h50000000, 1, 0, 0, 1, 3, 0, 11, 1);
        access(32'h50000000, 1, 0, 0, 2, 3, 0, 11, 2);
        access(32'h60000000, 1, 0, 0, 1, 0, 0, 8, 1);
        access(32'h60000000, 1, 0, 0, 2, 0, 0, 8, 2);
        access(32'h00800000, 1, 0, 0, 1, 0, 0, 8, 1);
        access(32'h00800000, 1, 0, 0, 2, 0, 0, 8, 2);
        fc = 7;
        access(32'h8000, 1, 0, 0, 32'hbad, 0, 0, 8, 32'hbad);
        fc = 5;
        overlay = 1;
        access(32'h8000, 1, 0, 0, 32'h0badcafe, 0, 0, 8, 32'h0badcafe);
        overlay = 0;
        read_ram(32'h8000, 3);
        access(32'h100, 1, 0, 0, 0, 0, 1, 8, 0);
        read_ram(32'h100, 8);

        // All 32 KiB remain resident, including both ends of the SRAM.
        for (integer a = 0; a < 32768; a += 4)
            read_ram(a, a == 4 || a == 'h100 ? 3 : 8);
        for (integer a = 0; a < 32768; a += 4) read_ram(a, 3);
        @(posedge clk);
        #1 reset = 1;
        @(posedge clk);
        #1 reset = 0;
        repeat (8192) @(posedge clk);
        read_ram(0, 8);
        read_ram(32'h7ffc, 8);
        $display("PASS: 3-clock hits, 8-clock misses and writes, write-through, inhibit and 32 KiB capacity (%0d board reads, %0d writes)",
                 board_reads, board_writes);
        $finish;
    end

    initial begin
        #2_000_000;
        $fatal(1, "cache test deadline");
    end
endmodule
