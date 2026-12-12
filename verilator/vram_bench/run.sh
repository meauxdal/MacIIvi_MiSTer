#!/usr/bin/env bash
set -eu
cd "$(dirname "$0")"
build=$(mktemp -d)
trap 'rm -r -- "$build"' EXIT
# Icarus requires a net for inout. Keep the controller's drive and sample
# sites intact by binding a separate driver to that net in the temp copy.
sed -E '/inout +reg +\[15:0\] +sd_data,/s/inout +reg/inout wire/;
        /^localparam RASCAS_DELAY/i reg [15:0] sd_drive;\nassign sd_data = sd_drive;
        s/\bsd_data( +<=)/sd_drive\1/' ../../rtl/sdram.v > "$build/sdram.v"
timeout 10s iverilog -g2012 -s tb_sdram_transactions -o "$build/tb" \
    tb_sdram_transactions.sv sdram_model.sv altddio_out_stub.v "$build/sdram.v"
timeout 10s vvp "$build/tb"
