#!/usr/bin/env bash
# Run from WSL with Icarus, Verilator and a C++ compiler.
set -eu
out=$(realpath -m "${1:?Pass a build directory}")
cd "$(dirname "$0")/.."
mkdir -p "$out"

iverilog -g2012 -s tb_iivx_cache -o "$out/cache.vvp" \
    verilator/tb_iivx_cache.sv rtl/cpu/iivx_cache.sv rtl/addrDecoder.v
timeout 10s vvp "$out/cache.vvp"

timeout 60s verilator --binary --timing -j 8 -Wno-fatal --top-module tb_iivx_cache_cpu \
    --Mdir "$out/cpu" rtl/cpu/mc68030/mc68030_pkg.sv \
    $(ls rtl/cpu/mc68030/*.sv | grep -v _pkg) \
    rtl/cpu/mc68030_iivi.sv rtl/cpu/iivx_cache.sv rtl/addrDecoder.v \
    verilator/tb_iivx_cache_cpu.sv > "$out/cpu-build.log" 2>&1 ||
    { tail -30 "$out/cpu-build.log"; exit 1; }
timeout 10s "$out/cpu/Vtb_iivx_cache_cpu"
