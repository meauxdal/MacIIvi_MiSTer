#!/usr/bin/env bash
# Build the whole core with the real SDRAM controller. From WSL:
#   verilator/top_bench/build.sh <build dir> [old] [irq|noegret] [verilator options]
# Then, from the repo root:
#   <build dir>/Vtb_top +frames=600 +shot=100 +out=<dir> [+fill=<seed>] [+rom=<file>]
# old builds the TG68K CPU. +define+IIVI_CPU32=1 builds the Performa 600, with
# +define+IIVI_IIVX=1 the IIvx. +define+IIVI_MODEL_SELECT=1 builds both models;
# +status=2 runs the Performa 600. +fill starts the SDRAM with random data.
set -eu
dir=$(realpath -m "$1"); shift
cd "$(dirname "$0")/../.."
cpu="+define+IIVI_MC68030=1 $(ls rtl/cpu/mc68030/*.sv | grep -v _pkg) rtl/cpu/mc68030_top_trace.sv rtl/cpu/mc68030_iivi.sv rtl/cpu/iivi_cpu_clocks.sv rtl/cpu/iivx_cache.sv $(ls rtl/fpu/*.v)"
if [ "${1:-}" = old ]; then
	shift
	cpu="rtl/tg68k/TG68KdotC_Kernel.v rtl/tg68k/TG68K_Cache_030.v rtl/tg68k/tg68k.v"
fi
# irq: interrupts from irq_sweep.svh for irq_loop.S, without the Egret, which
# would hold the CPU in reset for the first second.
egret=+define+USE_EGRET_CPU=1
if [ "${1:-}" = irq ]; then
	shift
	egret=+define+IRQ_SWEEP=1
# noegret: only the reset timer holds the CPU, for eight frames.
elif [ "${1:-}" = noegret ]; then
	shift
	egret=
fi
mkdir -p "$dir"
echo '`define BUILD_DATE "bench"' > "$dir/build_id.v"
verilator --cc --exe --build -j 16 -O3 --x-assign fast --x-initial fast \
	--noassert -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD \
	-Wno-MULTIDRIVEN -Wno-UNOPTFLAT -Wno-COMBDLY -Wno-INITIALDLY \
	-MAKEFLAGS "OPT_FAST=-O3\ -march=native OPT_SLOW=-O1" --top-module tb_top --Mdir "$dir" \
	-I"$dir" -I. -Irtl -Irtl/uart -Irtl/egret -Irtl/fpu -Irtl/fpu/ucode -Iverilator/top_bench \
	+define+IIVI_BENCH=1 +define+IIVI_POST_TRACE=1 $egret \
	+define+USE_ASC_AUDIO=1 +define+IIVI_WRITABLE_FLOPPY=1 "$@" \
	verilator/top_bench/stubs.sv rtl/cpu/mc68030/mc68030_pkg.sv $cpu \
	verilator/top_bench/tb_top.sv verilator/top_bench/sdram_chip.sv MacIIvi.sv \
	$(sed -n 's/^set_global_assignment -name [A-Z]*VERILOG_FILE \(.*\)$/\1/p' files.qip | tr -d '\r' |
	  grep -v 'pll_video.v\|egret_behavioral\|^MacIIvi.sv') \
	rtl/cd_audio.sv sys/mt32pi.sv sys/video_freak.sv sys/math.sv verilator/top_bench/main.cpp
