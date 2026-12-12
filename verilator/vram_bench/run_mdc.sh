#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/../.."
build=$(mktemp -d)
trap 'rm -r -- "$build"' EXIT
timeout 45s verilator --binary --timing --build-jobs 2 --Mdir "$build" \
    --top-module tb_mdc_sdram -GCACHE="${CACHE:-0}" -Wno-PINMISSING -Wno-WIDTH -Wno-TIMESCALEMOD \
    verilator/vram_bench/tb_mdc_sdram.sv verilator/vram_bench/sdram_model.sv \
    verilator/vram_bench/altddio_out_stub.v rtl/sdram.v rtl/addrController_top.v \
    rtl/addrDecoder.v rtl/nubus/nubus_video_mdc824.sv rtl/nubus/vram_ram.sv
timeout 45s "$build/Vtb_mdc_sdram" "$@"
