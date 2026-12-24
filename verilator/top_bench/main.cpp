// Clocks for tb_top, with a PPM of the picture every +shot=N frames.
#include "Vtb_top.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

static long arg(const char* name, long def) {
	std::string m = Verilated::commandArgsPlusMatch(name);
	size_t eq = m.find('=');
	return eq == std::string::npos ? def : atol(m.c_str() + eq + 1);
}

int main(int argc, char** argv) {
	Verilated::commandArgs(argc, argv);
	Vtb_top* t = new Vtb_top;
	long frames = arg("frames=", 100), shot = arg("shot=", 100);
	std::string out = Verilated::commandArgsPlusMatch("out=");
	out = out.size() > 5 ? out.substr(5) : "/tmp";
	std::vector<unsigned char> px, pic;
	int w = 0, width = 0, lines = 0, pw = 0, ph = 0, vphase = 0;
	long after = -1;
	bool de = false, vs = true;
	// A frame here is 1/60 s of clk_sys, whether or not the card scans.
	const unsigned long FRAME = 4 * 541667UL;
	for (unsigned long h = 0; !Verilated::gotFinish(); h++) {
		t->c65 = !(h & 1);
		t->c32 = !(h & 2);
		t->c16 = !(h & 4);
		vphase += 5035;   // 25.175 MHz against 65 MHz half periods
		if (vphase >= 13000) { vphase -= 13000; t->cvid = !t->cvid; }
		t->eval();
		if ((h & 3) == 2 && t->ce) {
			if (t->de) { px.push_back(t->r); px.push_back(t->g); px.push_back(t->b); w++; }
			else if (de) { width = w; w = 0; lines++; }
			de = t->de;
			if (vs && !t->vs) {
				pic.swap(px); pw = width; ph = lines;
				px.clear(); lines = 0; w = 0;
			}
			vs = t->vs;
		}
		if (h == 0 || h % FRAME) continue;
		long frame = h / FRAME;
		fflush(stdout);
		if (t->failed && after < 0) { printf("POST FAILURE OR SAD MAC\n"); after = frame + 3; }
		bool last = frame == frames || frame == after;
		if (ph && pic.size() >= (size_t)pw * ph * 3 && (frame % shot == 0 || last)) {
			char n[400];
			snprintf(n, sizeof n, "%s/f%05ld.ppm", out.c_str(), frame);
			if (FILE* f = fopen(n, "wb")) {
				fprintf(f, "P6 %d %d 255\n", pw, ph);
				fwrite(pic.data(), 1, (size_t)pw * ph * 3, f);
				fclose(f);
			}
		}
		if (last) break;
	}
	t->final();
	return 0;
}
