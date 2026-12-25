#!/usr/bin/env bash
# The IIfx's FPU test on the IIvx's CPU, FPU and bus adapter. From WSL:
#   verilator/fpu_bench/run.sh <build dir>
# Runs it on a 32-bit port, on a 16-bit port, and with interrupts.
set -eu
dir=$(realpath -m "$1")
cd "$(dirname "$0")/../.."
fpu=rtl/fpu/mc68882/mc68882
run() {
	local out=$dir/$1; shift
	mkdir -p "$out"
	# The board is slower than the IIfx bench's RAM, and has totals to print
	sed 's/i < max_cycles/i < max_cycles * 20/; s/delete dut;/dut->final(); delete dut;/' \
		verilator/fpu_bench/tb_fpu_adv.cpp > "$out/tb.cpp"
	verilator --cc --exe --build -j 5 -O3 --noassert -Wno-fatal -Wno-lint -Wno-style \
		-Wno-TIMESCALEMOD -Wno-MULTIDRIVEN --top-module fpu_adv_top --Mdir "$out" "$@" \
		rtl/cpu/mc68030/mc68030_pkg.sv ${fpu}_pkg.sv \
		$(ls rtl/cpu/mc68030/*.sv | grep -v _pkg) rtl/cpu/mc68030_iivi.sv \
		${fpu}_reg_rom.sv ${fpu}_apu.sv ${fpu}_cir_biu.sv ${fpu}_top.sv \
		verilator/fpu_bench/fpu_adv_top.sv "$out/tb.cpp" > "$out/build.log" 2>&1 ||
		{ tail -20 "$out/build.log"; return 1; }
	timeout 300 "$out/Vfpu_adv_top" > "$out/run.log" 2>&1 || true
}
run wide & run narrow +define+NARROW & run nmi +define+NMI & wait
for t in wide narrow nmi; do echo "== $t"; tail -12 "$dir/$t/run.log"; done
