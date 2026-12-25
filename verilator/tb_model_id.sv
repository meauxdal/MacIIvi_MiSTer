// From repo root: iverilog -g2012 -i -s tb_model_id -o /tmp/model_id \
//   rtl/dataController_top.sv verilator/tb_model_id.sv && vvp /tmp/model_id
module tb_model_id;
    reg [1:0] machine;
    reg [1:0] addr;
    wire [15:0] data;
    integer rom;
    reg [63:0] table_bytes;
    reg [63:0] gestalt_code;

    dataController_top dut (
        .machine(machine), .cpuAddrRegLo(addr), .cpuDataOut(data),
        .selectBoxID(1'b1), .selectIWM(1'b0), .selectVIA(1'b0),
        .selectSCC(1'b0), .selectSCSI(1'b0), .selectVDAC(1'b0),
        .selectPseudoVIA(1'b0), .selectASC(1'b0)
    );

    task check(input [1:0] model, input [31:0] expected, input integer gestalt);
        reg [31:0] id;
        reg [7:0] flag;
        begin
            machine = model;
            addr = 2'b10; #1;
            id[31:16] = data;
            addr = 2'b11; #1;
            id[15:0] = data;
            flag = table_bytes[63 - 8 * id[2:0] -: 8];
            $display("model=%0d ID=%h BoxFlag=%h Gestalt=%0d", model, id, flag, flag + 6);
            if (id !== expected || flag + 6 !== gestalt) $fatal(1, "Wrong model ID");
        end
    endtask

    initial begin
        rom = $fopen("releases/boot0.rom", "rb");
        if (!rom) $fatal(1, "Missing stock ROM");
        if ($fseek(rom, 'h4ab4a, 0) || $fread(table_bytes, rom) != 8)
            $fatal(1, "Missing BoxFlag table");
        // MOVEQ #0,D0 / MOVE.B BoxFlag,D0 / ADDQ.B #6,D0
        if ($fseek(rom, 'h16ae6, 0) || $fread(gestalt_code, rom) != 8 ||
            gestalt_code !== 64'h7000_1038_0cb3_5c00)
            $fatal(1, "Unexpected machine ID routine");
        $fclose(rom);
        check(0, 32'ha55a2016, 44);
        check(1, 32'ha55a2011, 45);
        check(2, 32'ha55a2015, 48);
        $finish;
    end
endmodule
