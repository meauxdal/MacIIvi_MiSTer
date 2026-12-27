#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")"
build=$(mktemp -d)
trap 'rm -r -- "$build"' EXIT
for scan in 0 1; do
    timeout 10s iverilog -g2012 -s tb_sdram_transactions \
        -Ptb_sdram_transactions.SCAN="$scan" -o "$build/tb" \
        tb_sdram_transactions.sv sdram_model.sv altddio_out_stub.v ../../rtl/sdram.v
    timeout 10s vvp "$build/tb"
done

# Use the board's actual SDRAM mode even when the video card is on DDR3.
echo '`define BUILD_DATE "bench"' > "$build/build_id.v"
for model in vi vx; do
    flags=(-DIIVI_MC68030 -DIIVI_JMFB)
    if [[ $model == vx ]]; then flags+=(-DIIVI_CPU32 -DIIVI_IIVX); fi
    timeout 5s iverilog -g2012 -E -I../.. -I"$build" "${flags[@]}" \
        -o "$build/board.sv" ../../MacIIvi.sv
    sed -nE '/localparam (MDC_SDRAM|SDRAM_BURST) =/p;
        s/.*sdram #\(\.ENABLE_SCAN\(([^)]+)\).*/localparam BOARD_SCAN = \1;/p' \
        "$build/board.sv" > "$build/board_mode.vh"
    echo "II$model JMFB"
    timeout 5s iverilog -g2012 -I"$build" "${flags[@]}" -s tb_sdram_transactions \
        -o "$build/tb" tb_sdram_transactions.sv sdram_model.sv altddio_out_stub.v ../../rtl/sdram.v
    timeout 5s vvp "$build/tb"
done
