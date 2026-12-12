`timescale 1ns/1ps

// Pin-level functional model adapted from 1316d2b's tb_sdram_vid.
// A shared data bus and inverted chip select model a 128 MB module.
module sdram_model (
    input wire clk,
    input wire [2:0] cmd,
    input wire chip,
    input wire [1:0] bank,
    input wire [12:0] addr,
    input wire [1:0] dqm,
    inout wire [15:0] dq
);
    localparam MRS = 3'b000, REFRESH = 3'b001, PRECHARGE = 3'b010,
               ACTIVE = 3'b011, WRITE = 3'b100, READ = 3'b101, NOP = 3'b111;

    // Tagged storage keeps the full address space without allocating 128 MB.
    localparam WORDS = 1024;
    bit used [0:WORDS-1];
    reg [25:0] tag [0:WORDS-1];
    reg [15:0] mem [0:WORDS-1];

    function automatic integer index_of(input [25:0] key);
        integer index, probes;
        begin
            index = (key ^ (key >> 10) ^ (key >> 20)) & (WORDS - 1);
            probes = 0;
            while (used[index] && tag[index] != key && probes < WORDS) begin
                index = (index + 1) % WORDS;
                probes = probes + 1;
            end
            if (probes == WORDS) $fatal(1, "SDRAM model storage exhausted");
            index_of = index;
        end
    endfunction

    bit [3:0] row_open [0:1];
    reg [12:0] open_row [0:1][0:3];
    bit precharged [0:1];
    bit configured [0:1];
    integer burst_length [0:1];
    integer refreshes [0:1];
    integer reads = 0, writes = 0;

    // CL2 plus one cycle of modeled round-trip delay, per the old bench.
    reg [15:0] pipe_data [0:2];
    bit [2:0] pipe_valid;
    reg [15:0] drive_data;
    bit drive_en;
    assign dq = drive_en ? drive_data : 16'hzzzz;

    integer remaining = 0;
    reg [15:0] burst_prefix;
    reg [9:0] burst_col;
    reg burst_close;
    integer i, index;

    initial begin
        refreshes[0] = 0;
        refreshes[1] = 0;
    end

    always @(posedge clk) begin
        drive_en <= pipe_valid[0];
        drive_data <= pipe_data[0];
        for (i = 0; i < 2; i = i + 1) pipe_data[i] <= pipe_data[i+1];
        pipe_valid <= {1'b0, pipe_valid[2:1]};

        if (remaining != 0) begin
            if (cmd !== NOP) $fatal(1, "SDRAM command during read burst");
            pipe_data[2] <= mem[index_of({burst_prefix, burst_col})];
            pipe_valid[2] <= 1;
            burst_col[2:0] <= burst_col[2:0] + 3'd1;
            remaining <= remaining - 1;
            if (remaining == 1 && burst_close)
                row_open[burst_prefix[15]][burst_prefix[14:13]] <= 0;
        end

        case (cmd)
            PRECHARGE: begin
                if (addr[10]) begin
                    row_open[chip] <= 0;
                    precharged[chip] <= 1;
                end else row_open[chip][bank] <= 0;
            end
            REFRESH: begin
                if (!precharged[chip] || row_open[chip] != 0)
                    $fatal(1, "REFRESH before precharge on chip %d", chip);
                refreshes[chip] = refreshes[chip] + 1;
            end
            MRS: begin
                if (!precharged[chip] || refreshes[chip] < 8 || row_open[chip] != 0)
                    $fatal(1, "MRS before initialization on chip %d", chip);
                if (addr !== 13'h220 && addr !== 13'h223)
                    $fatal(1, "Unsupported SDRAM mode %h", addr);
                burst_length[chip] <= (addr[2:0] == 3) ? 8 : 1;
                configured[chip] <= 1;
            end
            ACTIVE: begin
                if (!configured[chip] || row_open[chip][bank])
                    $fatal(1, "Invalid ACTIVE on chip %d bank %d", chip, bank);
                open_row[chip][bank] <= addr;
                row_open[chip][bank] <= 1;
            end
            READ, WRITE: begin
                if (!row_open[chip][bank])
                    $fatal(1, "CAS to closed bank on chip %d bank %d", chip, bank);
                index = index_of({chip, bank, open_row[chip][bank], addr[9:0]});
                if (cmd == WRITE) begin
                    writes = writes + 1;
                    used[index] = 1;
                    tag[index] = {chip, bank, open_row[chip][bank], addr[9:0]};
                    if (!dqm[0]) mem[index][7:0] = dq[7:0];
                    if (!dqm[1]) mem[index][15:8] = dq[15:8];
                end else begin
                    reads = reads + 1;
                    pipe_data[2] <= mem[index];
                    pipe_valid[2] <= 1;
                    remaining <= burst_length[chip] - 1;
                    burst_prefix <= {chip, bank, open_row[chip][bank]};
                    burst_col <= {addr[9:3], addr[2:0] + 3'd1};
                    burst_close <= addr[10];
                end
                if (addr[10] && (cmd == WRITE || burst_length[chip] == 1))
                    row_open[chip][bank] <= 0;
            end
            default: ;
        endcase
    end
endmodule
