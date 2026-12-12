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
