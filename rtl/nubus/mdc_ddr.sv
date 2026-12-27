// Apple 8*24 VRAM at DDR3 byte $30000000. One outstanding read.
// Each beat holds eight consecutive bytes, lowest address in lane zero.
module mdc_ddr (
    input clk, reset,
    input [18:0] cpu_addr,
    input [15:0] cpu_data,
    input [1:0] cpu_ds,
    input cpu_rd, cpu_wr,
    output reg cpu_ready,
    output reg [15:0] cpu_result,

    input line_start, line_end,
    input [26:0] line_addr,
    input [10:0] line_bytes,
    input [35:0] geometry,
    input pixel_en, direct,
    input [10:0] pixel_index,
    output [23:0] pixel,
    output reg pixel_valid,
    output reg [15:0] misses,

    input ddr_busy, ddr_valid,
    input [63:0] ddr_data,
    output reg [7:0] ddr_count, ddr_be,
    output reg [28:0] ddr_addr,
    output reg [63:0] ddr_write,
    output ddr_rd, ddr_we
);
    localparam [28:0] BASE = 29'h06000000;
    localparam IDLE = 0, COMMAND = 1, RESPONSE = 2;
    reg [1:0] state = IDLE;
    reg scan, writing, discard, last_scan;
    reg [7:0] beats;
    assign ddr_rd = state == COMMAND && !writing;
    assign ddr_we = state == COMMAND && writing;
    wire scan_beat = state == RESPONSE && scan && ddr_valid && !discard;

    // Collect adjacent masked stores in one beat. Flush before any CPU read.
    reg [16:0] pending_addr;
    reg [63:0] pending_data;
    reg [7:0] mask;
    reg [3:0] age;
    wire [16:0] word_addr = cpu_addr[18:2];
    wire [5:0] shift = {cpu_addr[1:0], 4'b0};
    wire merge = cpu_wr && !cpu_ready && (mask == 0 || pending_addr == word_addr);
    wire flush = |mask && !merge && (cpu_rd || (cpu_wr && !cpu_ready) || &age || &mask);
    wire read_cpu = cpu_rd && !cpu_ready && mask == 0;
    wire [15:0] halfword = ddr_data[shift +: 16];

    reg [16:0] fetch;
    reg [7:0] left, put;
    reg filling, armed, bank, show_bank, show;
    reg [35:0] job_geometry, show_geometry;
    reg [11:0] job_bytes, show_bytes;
    reg [2:0] job_skip, show_skip;
    wire [26:0] available = 27'h100000 - line_addr;
    wire [11:0] length = available < {16'd0,line_bytes} ? available[11:0] : {1'b0,line_bytes};
    wire [11:0] rounded = length + {9'd0,line_addr[2:0]} + 12'd7;
    wire [7:0] burst = left > 32 ? 8'd32 : left;
    wire request_scan = filling && left != 0;
    wire choose_scan = request_scan && (!last_scan || !(flush || read_cpu));

    // Keep accepted reads draining across a guest reset. Their data belongs
    // to the old transaction and must never acknowledge the next CPU access.
    always @(posedge clk) begin
        cpu_ready <= 0;
        if (merge) begin
            pending_addr <= word_addr;
            if (cpu_ds[1]) pending_data[shift +: 8] <= cpu_data[15:8];
            if (cpu_ds[0]) pending_data[shift + 6'd8 +: 8] <= cpu_data[7:0];
            mask <= mask | ({6'd0,cpu_ds[0],cpu_ds[1]} << {cpu_addr[1:0],1'b0});
            age <= 0;
            cpu_ready <= 1;
        end else if (!(&age)) age <= age + 1'b1;

        case (state)
            IDLE: if (!reset && (choose_scan || flush || read_cpu)) begin
                scan <= choose_scan;
                last_scan <= choose_scan;
                writing <= !choose_scan && flush;
                ddr_count <= choose_scan ? burst : 8'd1;
                ddr_addr <= BASE + {12'd0,choose_scan ? fetch : flush ? pending_addr : word_addr};
                ddr_be <= !choose_scan && flush ? mask : 8'hff;
                ddr_write <= pending_data;
                if (!choose_scan && flush) mask <= 0;
                discard <= 0;
                state <= COMMAND;
            end
            COMMAND: if (!ddr_busy) begin
                beats <= ddr_count;
                state <= writing ? IDLE : RESPONSE;
            end
            RESPONSE: if (ddr_valid) begin
                if (!scan && !discard) begin
                    cpu_result <= {halfword[7:0],halfword[15:8]};
                    cpu_ready <= 1;
                end
                beats <= beats - 1'b1;
                if (beats == 1) state <= IDLE;
            end
            default: state <= IDLE;
        endcase
        if (reset) begin
            cpu_ready <= 0;
            mask <= 0;
            age <= 0;
            discard <= 1;
            last_scan <= 0;
        end
    end

    always @(posedge clk) begin
        if (reset) begin
            armed <= 0;
            filling <= 0;
            show <= 0;
            show_bank <= 0;
            misses <= 0;
        end else begin
            if (line_start && !filling && line_addr < 27'h100000) begin
                bank <= !show_bank;
                fetch <= line_addr[19:3];
                left <= rounded[10:3];
                put <= 0;
                job_geometry <= geometry;
                job_bytes <= length;
                job_skip <= line_addr[2:0];
                armed <= 1;
                filling <= 1;
            end
            if (scan_beat) begin
                put <= put + 1'b1;
                fetch <= fetch + 1'b1;
                left <= left - 1'b1;
                if (left == 1) filling <= 0;
            end
            if (line_end) begin
                armed <= 0;
                show <= armed && !filling && job_geometry == geometry;
                if (armed && !filling) begin
                    show_bank <= bank;
                    show_bytes <= job_bytes;
                    show_skip <= job_skip;
                    show_geometry <= job_geometry;
                end
                if (filling) misses <= misses + 1'b1;
            end
        end
    end

    // Two interleaved RAMs supply the current beat and its successor.
    // A packed RGB triple can straddle their boundary at lanes 6 and 7.
    (* ramstyle = "M10K, no_rw_check" *) reg [63:0] even_ram [0:255], odd_ram [0:255];
    reg [63:0] even_q, odd_q;
    wire [10:0] pos = pixel_index + {8'd0,show_skip};
    reg [3:0] lane;
    always @(posedge clk) begin
        if (scan_beat && !put[0]) even_ram[{bank,put[7:1]}] <= ddr_data;
        if (scan_beat &&  put[0]) odd_ram[{bank,put[7:1]}] <= ddr_data;
        if (pixel_en) begin
            even_q <= even_ram[{show_bank,pos[10:4] + {6'b0,pos[3]}}];
            odd_q <= odd_ram[{show_bank,pos[10:4]}];
            lane <= pos[3:0];
            pixel_valid <= show && geometry == show_geometry &&
                           {1'b0,pixel_index} + (direct ? 12'd2 : 12'd0) < show_bytes;
        end
    end
    wire [127:0] pair = lane[3] ? {even_q,odd_q} : {odd_q,even_q};
    assign pixel = pair[{1'b0,lane[2:0],3'b0} +: 24];
endmodule
