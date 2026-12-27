#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")/../.."
build=$(mktemp -d)
trap 'rm -r -- "$build"' EXIT
timeout 45s verilator --binary --timing --build-jobs 2 --Mdir "$build" \
    --top-module tb_iivi_jmfb -Wno-PINMISSING -Wno-WIDTH \
    rtl/nubus/jmfb/iifx_pkg.sv rtl/nubus/jmfb/iifx_ddram_arb.sv \
    rtl/nubus/jmfb/nubus_jmfb_824.sv rtl/nubus/iivi_jmfb.sv \
    verilator/vram_bench/tb_iivi_jmfb.sv
timeout 45s "$build/Vtb_iivi_jmfb"
