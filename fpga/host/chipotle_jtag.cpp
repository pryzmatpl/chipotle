# SPDX-License-Identifier: Apache-2.0
/*
 * chipotle_jtag.cpp -- the host driver for the Chipotle NPU.
 *
 * It links against openFPGALoader's own Jtag class, so the MPSSE work is
 * exactly the code that already reads this board's chain: the Digilent
 * JTAG-HS2 on an FT232H, with the ARM Cortex-A9 first in the chain and
 * the xc7z010 PL second.
 *
 * Why this exists rather than a Python driver
 * -------------------------------------------
 * There are two host tools in this workspace for this board.  The CORDIC's
 * (fpga-jtag/server/cordic_jtag.cpp) WORKS; the other one
 * (fpga-jtag/server/jtag_master.c) reads all-ones on this chain, because
 * its chain order is inverted relative to the board.  So the frame
 * protocol below is copied from the working tool, verbatim, and the
 * measurement it relies on -- that the design's ID register reads back
 * at bits 5..36 of the shifted-out word -- is the one that was taken on
 * the board.
 *
 * The chain
 * ---------
 *   TDI -> [the PL's user DR] -> [the ARM DAP in bypass] -> TDO
 *
 * The PL is nearest TDI, so its forty bits are shifted in FIRST and they
 * come out LAST, and the ARM's one bypass bit is shifted in last and
 * comes out first.  The ARM's bypass bit is therefore APPENDED after the
 * frame, and the shifted-out word has the ARM's bit at bit 0 with the
 * PL's bits following it.
 *
 * The frame
 * ---------
 * Packed LSB first:
 *
 *   bit 0       the write flag (1 = write)
 *   bits 4:1    the register index
 *   bits 36:5   the data
 *
 * The frame is 39 bits, not 40: the CAPTURE at the start of a frame takes
 * the place of the frame's first shift, so only 39 of the frame's bits
 * reach the register.
 *
 * The read sequence
 * -----------------
 * The design latches the address out of EVERY frame it is sent, so the
 * address frames repeat the address.  Then a frame that CAPTUREs (the
 * value is loaded into the scan register at the capture at the start of a
 * frame), and then the frame that reads the value out.  The value cannot
 * be read in the frame that captures it: the frame's own bits are shifted
 * in while the value is shifted out, and they overwrite it before it has
 * all come out.
 *
 * Usage:
 *   chipotle_jtag idcode
 *   chipotle_jtag read <reg>
 *   chipotle_jtag write <reg> <val>
 *   chipotle_jtag run <vectors-dir>
 *   chipotle_jtag serve
 */

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <unistd.h>

#include "jtag.hpp"
#include "cable.hpp"
#include "part.hpp"

/* ── the chain ────────────────────────────────────────────────────────── */

/* The ARM's BYPASS opcode, four bits. */
#define ARM_IR_BYPASS 0xF

/* The BSCANE2 data register is 40 bits, and the ARM in bypass adds one
 * bit to the data register chain. */
#define SCAN_BITS 39
#define CHAIN_BITS (SCAN_BITS + 1)

/* The PL's user data register opcode. */
static unsigned g_ir_user = 0x02;

/* ── the register map ────────────────────────────────────────────────── */

/* Chipotle's map is in WORD INDICES (0x0..0xF), one 32-bit register
 * each -- unlike the CORDIC's, which is in byte offsets.  There is no
 * division by four here: doing that would ask for the wrong register,
 * which is exactly the bug the CORDIC's host hit. */
#define REG_ID 0x0
#define REG_VERSION 0x1
#define REG_CTRL 0x2
#define REG_STATUS 0x3
#define REG_CFG 0x4
#define REG_WADDR 0x5
#define REG_WDATA 0x6
#define REG_AADDR 0x7
#define REG_ADATA 0x8
#define REG_OADDR 0x9
#define REG_ODATA 0xA
#define REG_AMIN 0xB
#define REG_AMAX 0xC
#define REG_WCHK 0xD

#define CTRL_START (1u << 0)
#define CTRL_ZERO_ACC (1u << 1)
#define CTRL_CLR_VALID (1u << 2)

static Jtag *jtag;

/* ── the frame ───────────────────────────────────────────────────────── */

/*
 * Shift one frame through the PL's data register and return what comes
 * back.
 */
static uint32_t frame(uint64_t cmd)
{
	uint8_t tdi[8] = {0};
	uint8_t tdo[8] = {0};

	/* The frame is packed LSB first, so the first bit shifted in is the
	 * frame's bit 0.  The ARM's bypass bit is appended after the
	 * frame. */
	for (int i = 0; i < 5; i++)
		tdi[i] = (uint8_t)((cmd >> (8 * i)) & 0xFF);
	tdi[5] = 0xFF;

	jtag->shiftDR(tdi, tdo, CHAIN_BITS, Jtag::RUN_TEST_IDLE);
	jtag->flush();

	uint64_t out = 0;
	for (int i = 0; i < 6; i++)
		out |= (uint64_t)tdo[i] << (8 * i);

	/* The ARM's bypass bit is at bit 0, because the ARM is nearest TDO
	 * and its bit comes out first, and the PL's forty bits follow it.
	 * The value is the scan register's bits 34 down to 3, and they come
	 * out at bits 5 to 36 of the shifted-out word, in natural order.
	 *
	 * MEASURED on the board: the tool's raw mode prints the word for
	 * the ID register, and the ID constant shows up at shift 5. */
	return (uint32_t)((out >> 5) & 0xFFFFFFFFULL);
}

/*
 * Read one register.
 */
static uint32_t reg_read(unsigned reg)
{
	unsigned idx = reg & 0xF;

	/* The address frames name the register.  The design latches the
	 * address out of every frame it is sent, so these repeat it: a
	 * frame that named no register would clear it. */
	for (int i = 0; i < 8; i++)
		frame((uint64_t)idx << 1);

	/* The capture frame: the value is loaded at its start. */
	frame((uint64_t)idx << 1);

	/* The read frame: the value shifts out. */
	return frame((uint64_t)idx << 1);
}

/*
 * Write one register.
 */
static void reg_write(unsigned reg, uint32_t value)
{
	unsigned idx = reg & 0xF;
	uint64_t cmd = 1ull | ((uint64_t)idx << 1) |
		       ((uint64_t)(value & 0xFFFFFFFF) << 5);
	frame(cmd);
}

/* ── the chain setup ─────────────────────────────────────────────────── */

static void open_chain(const char *cable_name, const char *board_name)
{
	/* The cable table is indexed by name; digilent_hs2 is the Digilent
	 * JTAG-HS2 on an FT232H, which is what is on the board. */
	cable_t cable = cable_list[std::string(cable_name)];

	std::map<uint32_t, misc_device> no_misc_devices;

	jtag = new Jtag(cable, NULL, "", "", 6000000, 0, "", 0, false,
			"", no_misc_devices);

	/*
	 * Select the PL.
	 *
	 * The chain is TDI -> [the PL's TAP] -> [the ARM DAP] -> TDO:
	 * the PL is nearest TDI and the ARM is nearest TDO.  That is the
	 * order openFPGALoader's own device detection finds, and it is the
	 * opposite of what the other host in this workspace assumed --
	 * which is why that one reads all-ones here.
	 *
	 * device_select() also works out where the other device's bypass
	 * bits go, in both the instruction register and the data register:
	 * the ARM's four instruction bits go after the PL's six, and the
	 * ARM's one data bit goes after the PL's forty.
	 *
	 * Getting this wrong is not a small error.  The frames went into
	 * the ARM's bypass register instead of the PL's user register,
	 * so every register read back the same constant and no write ever
	 * reached the core.
	 */
	jtag->device_select(1);

	/* Put the chain into a known state. */
	jtag->go_test_logic_reset();
	jtag->set_state(Jtag::RUN_TEST_IDLE);
	jtag->flush();

	/*
	 * Load the PL's instruction register with the Xilinx user opcode,
	 * which is the path the BSCANE2 primitive is attached to.  The
	 * ARM's four bits with BYPASS are shifted after it, by
	 * device_select()'s own machinery.
	 */
	jtag->shiftIR((uint8_t)g_ir_user, 6, Jtag::RUN_TEST_IDLE);
	jtag->flush();
}

/* ── the vectors ─────────────────────────────────────────────────────── */

/*
 * Read a file of hex values, one per line.  `bits` is 8 or 32.
 */
static std::vector<uint32_t> read_hex_file(const char *path, int bits)
{
	std::vector<uint32_t> out;
	FILE *f = fopen(path, "r");
	if (!f)
		return out;
	char line[256];
	while (fgets(line, sizeof(line), f)) {
		char *p = line;
		while (*p == ' ' || *p == '\t')
			p++;
		if (*p == '\n' || *p == '\0' || *p == '#')
			continue;
		unsigned long v = strtoul(p, NULL, 16);
		out.push_back((uint32_t)v);
	}
	fclose(f);
	(void)bits;
	return out;
}

/* ── the run ─────────────────────────────────────────────────────────── */

/*
 * Run the real-model vectors on the board and compare.
 */
static int run_vectors(const char *vecdir)
{
	char path[1024];

	snprintf(path, sizeof(path), "%s/w_tiles.hex", vecdir);
	std::vector<uint32_t> w_all = read_hex_file(path, 8);
	snprintf(path, sizeof(path), "%s/a_tiles.hex", vecdir);
	std::vector<uint32_t> a_all = read_hex_file(path, 8);
	snprintf(path, sizeof(path), "%s/exp_tile0.hex", vecdir);
	std::vector<uint32_t> exp_tile0 = read_hex_file(path, 32);
	snprintf(path, sizeof(path), "%s/exp_full.hex", vecdir);
	std::vector<uint32_t> exp_full = read_hex_file(path, 32);

	if (w_all.empty() || a_all.empty() || exp_tile0.empty() ||
	    exp_full.empty()) {
		fprintf(stderr, "the vectors in %s are missing or empty\n", vecdir);
		return 2;
	}

	uint32_t id = reg_read(REG_ID);
	uint32_t cfg = reg_read(REG_CFG);
	unsigned lanes = cfg & 0xFF;
	unsigned depth = (cfg >> 8) & 0xFF;

	printf("[ok] ID = 0x%08x (expect 0x43485054 'CHPT')\n", id);
	printf("[ok] the board reports lanes=%u depth=%u\n", lanes, depth);
	if (id != 0x43485054u) {
		fprintf(stderr, "WRONG ID -- is the Chipotle bitstream loaded?\n");
		return 2;
	}

	unsigned nw = lanes * depth;
	unsigned n_tiles = (unsigned)(w_all.size() / nw);
	if (n_tiles > (unsigned)(a_all.size() / depth))
		n_tiles = (unsigned)(a_all.size() / depth);
	printf("[ok] %u tiles of %ux%u\n", n_tiles, depth, lanes);

	int errors = 0;

	/* Zero the accumulators so the run starts clean. */
	reg_write(REG_CTRL, CTRL_ZERO_ACC);

	for (unsigned tile = 0; tile < n_tiles; tile++) {
		/* The weights: four bytes per WDATA write. */
		reg_write(REG_WADDR, 0);
		for (unsigned i = 0; i < nw; i += 4) {
			uint32_t v = 0;
			for (unsigned b = 0; b < 4; b++)
				v |= (w_all[tile * nw + i + b] & 0xFF) << (8 * b);
			reg_write(REG_WDATA, v);
		}
		/* The activations. */
		reg_write(REG_AADDR, 0);
		for (unsigned i = 0; i < depth; i += 4) {
			uint32_t v = 0;
			for (unsigned b = 0; b < 4; b++)
				v |= (a_all[tile * depth + i + b] & 0xFF) << (8 * b);
			reg_write(REG_ADATA, v);
		}

		/* Start the wave and wait for the completion COUNTER to
		 * change.  VALID is not enough to wait on: it is sticky,
		 * and its clear-then-set window is far shorter than a
		 * register read over JTAG, so the host always saw VALID
		 * still high from the previous job.  A counter cannot be
		 * missed: if it changed, a wave completed. */
		uint32_t before = reg_read(REG_STATUS) >> 16;
		reg_write(REG_CTRL, CTRL_START);
		uint32_t st = before;
		for (int spins = 0; spins < 2000; spins++) {
			st = reg_read(REG_STATUS);
			if ((st >> 16) != before)
				break;
		}
		if ((st >> 16) == before) {
			fprintf(stderr, "timeout waiting for wave %u\n", tile);
			errors++;
			break;
		}

		if (tile == 0) {
			printf("\n=== the first tile, on silicon ===\n");
			for (unsigned l = 0; l < lanes; l++) {
				reg_write(REG_OADDR, l);
				uint32_t got = reg_read(REG_ODATA);
				int ok = (got == exp_tile0[l]);
				printf("  lane %u: got %u  expect %u  %s\n", l, got,
				       exp_tile0[l], ok ? "ok" : "MISMATCH");
				if (!ok)
					errors++;
			}
		}
	}

	printf("\n=== the full %u-term dot product, on silicon ===\n",
	       n_tiles * depth);
	for (unsigned l = 0; l < lanes; l++) {
		reg_write(REG_OADDR, l);
		uint32_t got = reg_read(REG_ODATA);
		int ok = (got == exp_full[l]);
		printf("  lane %u: got %u  expect %u  %s\n", l, got, exp_full[l],
		       ok ? "ok" : "MISMATCH");
		if (!ok)
			errors++;
	}

	printf("\n=== %d errors ===\n", errors);
	printf("%s\n", errors == 0 ? "HW PASS" : "HW FAIL");
	return errors == 0 ? 0 : 1;
}

/* ── the server ──────────────────────────────────────────────────────── */

/*
 * A long-lived driver: one JTAG handle, one line per command, so a
 * caller can do thousands of operations without paying the USB open and
 * the process start for each one.
 *
 *   {"op":"read","reg":0}          -> {"ok":1,"v":...}
 *   {"op":"write","reg":2,"v":8}   -> {"ok":1}
 *   {"op":"quit"}                  -> exits
 */
static int serve(void)
{
	printf("{\"ok\":1,\"ready\":1}\n");
	fflush(stdout);

	char line[4096];
	setvbuf(stdout, NULL, _IOLBF, 0);
	while (fgets(line, sizeof(line), stdin)) {
		char opname[32] = {0};
		if (sscanf(line, "{\"op\":\"%31[^\"]\"", opname) != 1) {
			printf("{\"ok\":0,\"error\":\"bad line\"}\n");
			continue;
		}
		if (strcmp(opname, "quit") == 0)
			break;
		if (strcmp(opname, "read") == 0) {
			unsigned reg = 0;
			sscanf(strstr(line, "\"reg\":") ? strstr(line, "\"reg\":")
						       : "",
			       "\"reg\":%u", &reg);
			printf("{\"ok\":1,\"v\":%u}\n", reg_read(reg));
		} else if (strcmp(opname, "write") == 0) {
			unsigned reg = 0;
			unsigned v = 0;
			sscanf(strstr(line, "\"reg\":") ? strstr(line, "\"reg\":")
						       : "",
			       "\"reg\":%u", &reg);
			sscanf(strstr(line, "\"v\":") ? strstr(line, "\"v\":") : "",
			       "\"v\":%u", &v);
			reg_write(reg, v);
			printf("{\"ok\":1}\n");
		} else {
			printf("{\"ok\":0,\"error\":\"unknown op\"}\n");
		}
	}
	return 0;
}

/* ── main ────────────────────────────────────────────────────────────── */

static void usage(void)
{
	fprintf(stderr,
		"usage: chipotle_jtag idcode | read <reg> | write <reg> <val> |\n"
		"                     run <vectors-dir> | serve\n");
	exit(2);
}

int main(int argc, char **argv)
{
	const char *cable = "digilent_hs2";
	const char *board = nullptr;
	int opt;

	while ((opt = getopt(argc, argv, "c:b:i:")) != -1) {
		switch (opt) {
		case 'c': cable = optarg; break;
		case 'b': board = optarg; break;
		case 'i': g_ir_user = (unsigned)strtoul(optarg, NULL, 0); break;
		default: usage();
		}
	}

	if (argc < 2)
		usage();

	open_chain(cable, board);

	if (strcmp(argv[1], "idcode") == 0) {
		jtag->go_test_logic_reset();
		jtag->set_state(Jtag::RUN_TEST_IDLE);
		jtag->flush();
		uint8_t tdi[8] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
		uint8_t tdo[8] = {0};
		jtag->shiftDR(tdi, tdo, 32, Jtag::RUN_TEST_IDLE);
		jtag->flush();
		uint32_t raw = 0;
		for (int i = 0; i < 4; i++)
			raw |= (uint32_t)tdo[i] << (8 * i);
		printf("raw idcode word = 0x%08x\n", raw);
		return 0;
	}

	if (strcmp(argv[1], "read") == 0) {
		if (argc < 3) usage();
		unsigned reg = (unsigned)strtoul(argv[2], NULL, 0);
		printf("0x%08x\n", reg_read(reg));
		return 0;
	}
	if (strcmp(argv[1], "write") == 0) {
		if (argc < 4) usage();
		unsigned reg = (unsigned)strtoul(argv[2], NULL, 0);
		uint32_t val = (uint32_t)strtoul(argv[3], NULL, 0);
		reg_write(reg, val);
		return 0;
	}
	if (strcmp(argv[1], "run") == 0) {
		if (argc < 3) usage();
		return run_vectors(argv[2]);
	}
	if (strcmp(argv[1], "serve") == 0)
		return serve();

	usage();
	return 2;
}
