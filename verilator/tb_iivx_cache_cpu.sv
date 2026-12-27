`timescale 1ns/1ps

module tb_iivx_cache_cpu;
    reg clk_cpu = 0, clk_bus = 0, reset = 1, phi2 = 0;
    always #5 clk_bus = ~clk_bus;
    always @(posedge clk_bus) clk_cpu = ~clk_cpu;
    always @(posedge clk_cpu) phi2 <= !phi2;

    wire [31:0] addr, dout;
    wire [2:0] fc;
    wire [3:0] be;
    wire as_n, rw;
    reg dtack_n = 1;
    reg [31:0] din;
    reg [31:0] pending_data;
    reg read_pending = 0;
    wire wide = addr < 65536;
    mc68030_iivi #(.FAST(1), .L2(1)) dut (
        .clk(clk_cpu), .clk_cpu(clk_cpu), .clk_bus(clk_bus), .reset(reset),
        .phi1(!phi2), .phi2(phi2), .addr(addr), .fc(fc), .as_n(as_n),
        .rw_n(rw), .be(be), .dout32(dout), .din32(din), .din(din[31:16]),
        .wide(wide), .dtack_n(dtack_n), .berr(1'b0), .cacheable(wide),
        .overlay(1'b0), .ram_size_bytes(27'h10000), .ipl(3'b111), .vpa_n(1'b1)
    );

    reg [31:0] ram [0:16383];
    integer io_reads = 0, board_reads = 0, board_writes = 0;
    localparam [31:0] TARGET = 32'h2008;
    localparam [31:0] CONFLICT = 32'ha008;
    localparam [31:0] DONE = 32'h2010;
    localparam [31:0] L1_MARK = 32'h2014;
    always @(posedge clk_cpu) begin
        // DTACK is visible before the registered read data reaches the adapter.
        read_pending <= 0;
        if (read_pending) din <= pending_data;
        if (as_n) dtack_n <= 1;
        else if (dtack_n) begin
            dtack_n <= 0;
            if (wide) begin
                if (rw) begin
                    pending_data <= ram[addr[15:2]];
                    read_pending <= 1;
                    if ({addr[31:2], 2'b00} == TARGET) board_reads <= board_reads + 1;
                end else begin
                    for (integer lane = 0; lane < 4; lane++)
                        if (be[lane]) ram[addr[15:2]][8*lane +: 8] <= dout[8*lane +: 8];
                    if ({addr[31:2], 2'b00} == TARGET) board_writes <= board_writes + 1;
                end
            end else if (rw && addr == 32'h50000000) begin
                io_reads <= io_reads + 1;
                din <= {16'(io_reads + 1), 16'b0};
            end
        end
    end

    time cycle_start;
    reg [31:0] cycle_addr;
    bit cycle_read, l1_active;
    integer reads = 0, l1_reads = 0, writes = 0, conflicts = 0, clocks;
    integer bf_reads = 0, bf_writes = 0;
    bit pmove_seen;
    always @(posedge clk_cpu) if (!reset && dut.cpu.upc_cur == 11'h6b6) begin
        if (dut.cpu.uword.au_op != mc68030_pkg::AU_ADVANCE_IR ||
            dut.cpu.uword.seq_op != mc68030_pkg::SEQ_END_INST)
            $fatal(1, "PMOVE discarded prefetch");
        pmove_seen = 1;
    end
    always @(negedge dut.cpu_as_n) begin
        if (dut.cpu_a >= 'h300d && dut.cpu_a <= 'h3010) begin
            if (dut.cpu_a != 'h300d || dut.cpu_siz != 2'b01)
                $fatal(1, "BFINS address %h size %b", dut.cpu_a, dut.cpu_siz);
            if (dut.cpu_rw_n) bf_reads++;
            else bf_writes++;
        end
        cycle_start = $time;
        cycle_addr = {dut.cpu_a[31:2], 2'b00};
        cycle_read = dut.cpu_rw_n;
    end

    always @(posedge dut.cpu_as_n) if (!reset && cycle_start != 0) begin
        clocks = int'(($time - cycle_start) / 20) + 1;
        if (cycle_addr == TARGET) begin
            if (!cycle_read) begin
                if (clocks != 8) $fatal(1, "write took %0d clocks", clocks);
                writes++;
            end else if (l1_active) begin
                if (clocks != 3) $fatal(1, "L1 fill took %0d clocks", clocks);
                l1_reads++;
            end else begin
                if (clocks != ((reads == 0 || reads == 4) ? 8 : 3))
                    $fatal(1, "target read %0d took %0d clocks", reads, clocks);
                reads++;
            end
        end
        if (cycle_addr == CONFLICT && cycle_read) begin
            if (clocks != 8) $fatal(1, "conflict took %0d clocks", clocks);
            conflicts++;
        end
        if (cycle_addr == L1_MARK && !cycle_read) l1_active = 1;
    end

    integer pc = 'h100;
    task automatic emit(input [15:0] op);
        if (pc[1]) ram[pc >> 2][15:0] = op;
        else ram[pc >> 2][31:16] = op;
        pc += 2;
    endtask

    task automatic check_long(input [15:0] a, input [31:0] expected);
        emit(16'h2038); emit(a);                   // move.l a.w,d0
        emit(16'h0c80); emit(expected[31:16]); emit(expected[15:0]);
        emit(16'h6702); emit(16'h4afc);            // beq.s over illegal
    endtask

    task automatic check_io(input [15:0] expected);
        emit(16'h3039); emit(16'h5000); emit(0);   // move.w $50000000,d0
        emit(16'h0c40); emit(expected);
        emit(16'h6702); emit(16'h4afc);
    endtask

    initial begin
        ram[0] = 32'h0000f000;
        ram[1] = 32'h00000100;
        ram[4] = 32'h00000400;                   // illegal instruction vector
        ram[256] = 32'h60fe60fe;                 // failure loop at $400
        ram[TARGET >> 2] = 32'h12345678;
        ram[CONFLICT >> 2] = 32'h89abcdef;
        emit(16'h3e3c); emit(4095);              // wait for reset tag clear
        emit(16'h51cf); emit(16'hfffe);
        ram['h300c >> 2] = 32'h55081234;
        emit(16'h287c); emit(0); emit(16'h3000); // movea.l #$3000,a4
        emit(16'h7002);                          // moveq #2,d0
        emit(16'hefec); emit(16'h0182); emit(13); // bfins d0,13(a4){6:2}
        ram['h3100 >> 2] = 0;
        emit(16'h207c); emit(0); emit(16'h3100);
        emit(16'hf010); emit(16'h4000);          // pmove (a0),tc
        check_long(TARGET[15:0], 32'h12345678);
        check_long(TARGET[15:0], 32'h12345678);
        emit(16'h11fc); emit(16'h00aa); emit(16'h2009);
        check_long(TARGET[15:0], 32'h12aa5678);
        emit(16'h31fc); emit(16'hbeef); emit(16'h200a);
        check_long(TARGET[15:0], 32'h12aabeef);
        // Use A0 for the conflict address to avoid sign extending abs.w.
        emit(16'h207c); emit(0); emit(CONFLICT[15:0]);
        emit(16'h2010);
        check_long(TARGET[15:0], 32'h12aabeef);
        check_io(1);
        check_io(2);
        emit(16'h21fc); emit(0); emit(1); emit(L1_MARK[15:0]);
        emit(16'h203c); emit(0); emit(16'h0909);
        emit(16'h4e7b); emit(16'h0002);          // movec d0,cacr
        check_long(TARGET[15:0], 32'h12aabeef);
        check_long(TARGET[15:0], 32'h12aabeef);
        emit(16'h21fc); emit(16'hcafe); emit(16'hbabe); emit(DONE[15:0]);
        emit(16'h60fe);
        repeat (10) @(negedge clk_cpu);
        #1 reset = 0;
        wait (ram[DONE >> 2] == 32'hcafebabe || dut.cpu.dbg_pc == 32'h400);
        if (dut.cpu.dbg_pc == 32'h400) $fatal(1, "guest data comparison failed");
        if (!pmove_seen || bf_reads != 1 || bf_writes != 1 || ram['h300c >> 2] !== 32'h550a1234)
            $fatal(1, "PMOVE %b, BFINS %0d/%0d data %h", pmove_seen, bf_reads, bf_writes, ram['h300c >> 2]);
        $display("PASS: BFINS byte cycles and PMOVE prefetch micro-op");
        if (reads != 5 || writes != 2 || conflicts != 1 || l1_reads != 1 ||
            board_reads != 2 || board_writes != 2 || io_reads != 2 ||
            ram[TARGET >> 2] !== 32'h12aabeef)
            $fatal(1, "CPU %0d/%0d rd/wr, conflict %0d, L1 fills %0d, board %0d/%0d rd/wr, I/O %0d",
                   reads, writes, conflicts, l1_reads, board_reads, board_writes, io_reads);
        $display("PASS: 68030 pins, 3-clock hits, 8-clock board cycles, write-through, I/O bypass and L1 fill");
        $finish;
    end

    initial begin
        #2_000_000;
        $fatal(1, "CPU cache test deadline, PC %h", dut.cpu.dbg_pc);
    end
endmodule
