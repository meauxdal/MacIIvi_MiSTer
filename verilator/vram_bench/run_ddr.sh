#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/../.."
build=$(mktemp -d)
trap 'rm -r -- "$build"' EXIT
timeout 45s verilator --binary --timing --build-jobs 2 --Mdir "$build" \
    --top-module tb_mdc_ddr -Wno-PINMISSING -Wno-WIDTH -Wno-TIMESCALEMOD \
    verilator/vram_bench/tb_mdc_ddr.sv rtl/nubus/mdc_ddr.sv rtl/nubus/nubus_video_mdc824.sv
timeout 45s "$build/Vtb_mdc_ddr"
