// IIvx motherboard cache: 8192 physically tagged longwords.
module iivx_cache (
    input  wire        clk,              // 68030 bus clock (twice CPU clock)
    input  wire        reset,
    input  wire        as_n,
    input  wire [31:0] addr,
    input  wire [2:0]  fc,
    input  wire        read_cycle,
    input  wire        ciout_n,
    input  wire        overlay,
    input  wire [26:0] ram_size_bytes,
    output wire        hit,
    output wire [31:0] data,

    input  wire        board_complete,   // successful 32-bit board cycle
    input  wire [31:0] board_rdata,
    input  wire [31:0] board_wdata,
    input  wire [3:0]  board_be
);
    wire ram, rom;
    addrDecoder decode (
        .address(addr), ._cpuAS(1'b0), ._cpuRW(read_cycle),
        .memoryOverlayOn(overlay), .ram_size_bytes(ram_size_bytes),
        .selectRAM(ram), .selectROM(rom)
    );

    wire cacheable = !overlay && ciout_n && fc != 3'b111 && (ram || rom);
    wire [12:0] index = addr[14:2];
    wire [16:0] tag = addr[31:15];
    reg clearing = 1'b1;
    reg [12:0] clear_index = 0;
    reg lookup_valid = 1'b0;
    reg board_complete_d = 1'b0;

    (* ramstyle = "M10K, no_rw_check" *) reg [17:0] tags [0:8191];
    reg [17:0] tag_q;
    wire tag_match = lookup_valid && (tag_q == {1'b1, tag});
    assign hit = !reset && !clearing && !as_n && read_cycle && cacheable && tag_match;

    // The board ACK is held for two bus clocks. Commit it once.
    wire complete = !as_n && board_complete && !board_complete_d && fc != 3'b111;
    wire fill = complete && read_cycle && cacheable;
    wire write_hit = complete && !read_cycle && ram && tag_match;
    wire invalidate = write_hit && !cacheable;
    wire [12:0] tag_index = clearing ? clear_index : index;
    wire [17:0] tag_wr_data = clearing ? 18'd0 : {fill, tag};
    wire tag_we = !reset && (clearing || fill || invalidate);

    // Read on the bus clock after the BIU puts out the address in S0.
    always @(posedge clk) begin
        board_complete_d <= !reset && board_complete;
        tag_q <= tags[tag_index];
        if (tag_we) tags[tag_index] <= tag_wr_data;
        lookup_valid <= !reset && !clearing;
        if (reset) begin
            clearing <= 1'b1;
            clear_index <= 0;
        end else if (clearing) begin
            clear_index <= clear_index + 1'b1;
            if (&clear_index) clearing <= 1'b0;
        end
    end

    // A write always goes to the board. Merge bytes only into a resident word.
    genvar lane;
    generate for (lane = 0; lane < 4; lane = lane + 1) begin : g_byte
        (* ramstyle = "M10K, no_rw_check" *) reg [7:0] words [0:8191];
        reg [7:0] data_q;
        wire write_lane = write_hit && cacheable && board_be[lane];
        always @(posedge clk) begin
            data_q <= words[index];
            if (!reset && !clearing && (fill || write_lane))
                words[index] <= fill ? board_rdata[8*lane +: 8] : board_wdata[8*lane +: 8];
        end
        assign data[8*lane +: 8] = data_q;
    end endgenerate
endmodule
