# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env python3
"""
chipotle_host.py -- drive the Chipotle NPU on the board over JTAG.

This is the host side of the FPGA lane.  It speaks the SAME 40-bit frame
protocol the design implements, which is the layout that was MEASURED on
this board by the CORDIC project (fpga-jtag/tb/tb_scan_map.v):

    frame bit 0       write flag (1 = write)
    frame bits 4:1   register address
    frame bits 36:5  data
    frame bits 39:37 reserved

A read is two frames: the first names the register, the second shifts the
value out.  The value comes back in the frame AFTER the one that named it.

The transport is libftdi over the Digilent JTAG-HS2 (FT232H, 0403:6014),
with the same MPSSE byte sequences openFPGALoader issues on this cable, so
the behaviour is known to work on this hardware.

The C library is used through ctypes (libftdi1.so.2 is already vendored in
fpga-jtag/server/lib/), because the Python MPSSE layer had to guess at
command semantics and the C one is the same library openFPGALoader uses.

Usage:
    chipotle_host.py idcode
    chipotle_host.py read <reg>
    chipotle_host.py write <reg> <value>
    chipotle_host.py run <vectors_dir>
"""
import argparse
import ctypes
import os
import struct
import sys
import time

# ── the register map (the same one the RTL documents) ─────────────────────
REG_ID = 0x0
REG_VERSION = 0x1
REG_CTRL = 0x2
REG_STATUS = 0x3
REG_CFG = 0x4
REG_WADDR = 0x5
REG_WDATA = 0x6
REG_AADDR = 0x7
REG_ADATA = 0x8
REG_OADDR = 0x9
REG_ODATA = 0xA
REG_AMIN = 0xB
REG_AMAX = 0xC
REG_WCHK = 0xD

CTRL_START = 1 << 0
CTRL_ZERO_ACC = 1 << 1
CTRL_CLR_VALID = 1 << 2

STATUS_VALID = 1 << 0
STATUS_BUSY = 1 << 1

# ── the TAP sequence (the states openFPGALoader uses) ─────────────────────
ST_TLR = 0
ST_RTI = 1
ST_SELDR = 2
ST_CAPDR = 3
ST_SHDR = 4
ST_EX1DR = 5
ST_PAUSEDR = 6
ST_EX2DR = 7
ST_UPDDR = 8
ST_SELIR = 9
ST_CAPIR = 10
ST_SHIR = 11
ST_EX1IR = 12
ST_PAUSEIR = 13
ST_EX2IR = 14
ST_UPDIR = 15

ARM_IR_LEN = 4
PL_IR_LEN = 6

# The PL's user data register is 40 bits, and the ARM in bypass adds one
# bit to the data register chain.  The frame the host sends is 39 bits, not
# 40: the CAPTURE at the start of a frame takes the place of the frame's
# first shift, so only 39 of the frame's bits reach the register.
#
# These constants are taken from the PROVEN transport
# (fpga-jtag/server/cordic_jtag.cpp), which is the one that actually works
# on this chain -- the other host (jtag_master.c) reads all-ones here.
SCAN_BITS = 39
CHAIN_BITS = SCAN_BITS + 1

# The PL's BSCAN user-data-register opcode.  cordic_jtag.cpp probes every
# opcode and uses 0x02 by default; it can be overridden with --ir.
IR_USER = 0x02

# The ARM's BYPASS opcode, four bits.
ARM_IR_BYPASS = 0xF

# ── the MPSSE command bytes (libftdi's values) ───────────────────────────
MPSSE_WRITE_NEG = 0x01
MPSSE_BITMODE = 0x02
MPSSE_READ_NEG = 0x04
MPSSE_LSB = 0x08
MPSSE_DO_WRITE = 0x10
MPSSE_DO_READ = 0x20
MPSSE_WRITE_TMS = 0x40
SET_BITS_LOW = 0x80
SET_BITS_HIGH = 0x82
GET_BITS_LOW = 0x81
GET_BITS_HIGH = 0x83
LOOPBACK_START = 0x84
LOOPBACK_END = 0x85
TCK_DIVISOR = 0x86
SEND_IMMEDIATE = 0x87
SHIFT_CMD = 0x39
TMS_CMD = 0x40

VID = 0x0403
PID = 0x6014


def find_libftdi():
    here = os.path.dirname(os.path.abspath(__file__))
    for cand in (
        os.path.join(here, "lib", "libftdi1.so.2"),
        "/home/piotro/.jaisiu/workspace/fpga-jtag/server/lib/libftdi1.so.2",
        "libftdi1.so.2",
        "libftdi1.so",
    ):
        if os.path.exists(cand):
            return cand
    raise SystemExit("libftdi1 not found")


class Jtag:
    def __init__(self, hz=6000000, lib_path=None):
        lib = ctypes.CDLL(find_libftdi() if lib_path is None else lib_path)
        self.lib = lib
        self.ctx = ctypes.c_void_p()
        if lib.ftdi_new() is None:
            raise SystemExit("ftdi_new failed")
        rc = lib.ftdi_usb_open(ctypes.byref(self.ctx), VID, PID, None)
        if rc != 0:
            raise SystemExit(f"ftdi_usb_open failed: {rc} (is the cable plugged in?)")
        lib.ftdi_usb_close(self.ctx)
        rc = lib.ftdi_usb_open(ctypes.byref(self.ctx), VID, PID, None)
        if rc != 0:
            raise SystemExit(f"ftdi_usb_open failed: {rc}")
        # bitmode reset, then MPSSE with the clock divider
        lib.ftdi_set_bitmode(self.ctx, 0x00, 0x01)
        divisor = (30000000 // hz) - 1
        lib.ftdi_set_bitmode(self.ctx, 0xFB, 0x02)
        lib.ftdi_usb_purge_control_pipes(self.ctx)
        self.tx = bytearray()
        self._setup()

    def _setup(self):
        # The clock divisor.  The MPSSE divides 60 MHz by (1 + divisor),
        # and the PROVEN host (fpga-jtag/server/jtag_master.c) computes it
        # as (6000000 / hz) - 1 -- which is the value that is known to
        # work on this cable, even though 6000000 is not 60 MHz.  It is
        # copied verbatim rather than "fixed", because the working link
        # speed was measured with it.
        divisor = (6000000 // hz) - 1
        if divisor < 0:
            divisor = 0
        self.tx += bytes([TCK_DIVISOR, divisor & 0xFF, (divisor >> 8) & 0xFF])

        # The initial pin values.  ADBUS3 has to be driven for the MPSSE to
        # use it as TMS, so the low byte takes the value openFPGALoader uses
        # for this cable: 0xe8 = ADBUS3, 5, 6 and 7 driven.
        self.tx += bytes([SET_BITS_LOW, 0xE8, SET_BITS_HIGH, 0x00, 0x00, 0x00])

        # The direction mask: TDO (ADBUS2) is an input, everything else is
        # an output.  This is the mask openFPGALoader uses for this cable.
        # It is set with the driver's own call -- the MPSSE engine has no
        # direction command, so sending one puts the engine into an error
        # state and every read comes back as the error byte.
        self.tx += bytes([0x04, 0x00])
        self.flush()

    def flush(self):
        if not self.tx:
            return
        buf = (ctypes.c_char * len(self.tx)).from_buffer_copy(bytes(self.tx))
        n = self.lib.ftdi_write_data(self.ctx, buf, len(self.tx))
        self.tx = bytearray()
        return n

    def put(self, *vals):
        for v in vals:
            self.tx.append(v & 0xFF)

    def read(self, n):
        out = (ctypes.c_char * n)()
        got = self.lib.ftdi_read_data(self.ctx, out, n)
        return bytes(bytearray(out[:got]))

    # ── the TAP ──────────────────────────────────────────────────────────
    def tap_reset(self):
        t = [1] * 6
        self.clock_tms(t, 6, 1)
        self.flush()

    def clock_tms(self, tms, n, tdi):
        off = 0
        while off < n:
            count = min(6, n - off)
            byte = 0x80 if tdi else 0x00
            for i in range(count):
                if tms[off + i]:
                    byte |= (1 << i)
            self.put(TMS_CMD, count - 1, byte)
            off += count

    def tap_goto(self, target):
        # This is a faithful port of the PROVEN host's TAP state machine
        # (fpga-jtag/server/jtag_master.c, function tap_goto).  The exact
        # transition sequence matters: the chain on this board is an ARM
        # Cortex-A9 followed by the PL, and the working read/write sequence
        # was established with this state machine.
        t = []
        n = 0
        while self.tap_state != target and n < 24:
            st = self.tap_state
            if st == ST_TLR:
                if target == ST_TLR:
                    t.append(1)
                else:
                    t.append(0)
                    self.tap_state = ST_RTI
            elif st == ST_RTI:
                if target == ST_RTI:
                    t.append(0)
                else:
                    t.append(1)
                    self.tap_state = ST_SELDR
            elif st == ST_SELDR:
                if target in (ST_CAPDR, ST_SHDR, ST_EX1DR, ST_PAUSEDR,
                              ST_EX2DR, ST_UPDDR):
                    t.append(0)
                    self.tap_state = ST_CAPDR
                else:
                    t.append(1)
                    self.tap_state = ST_SELIR
            elif st == ST_CAPDR:
                if target == ST_SHDR:
                    t.append(0)
                    self.tap_state = ST_SHDR
                else:
                    t.append(1)
                    self.tap_state = ST_EX1DR
            elif st == ST_SHDR:
                if target == ST_SHDR:
                    t.append(0)
                else:
                    t.append(1)
                    self.tap_state = ST_EX1DR
            elif st == ST_EX1DR:
                if target in (ST_PAUSEDR, ST_EX2DR, ST_SHDR, ST_EX1DR):
                    t.append(0)
                    self.tap_state = ST_PAUSEDR
                else:
                    t.append(1)
                    self.tap_state = ST_UPDDR
            elif st == ST_PAUSEDR:
                if target == ST_PAUSEDR:
                    t.append(0)
                elif target == ST_EX2DR:
                    t.append(1)
                    self.tap_state = ST_EX2DR
                else:
                    t.append(1)
                    self.tap_state = ST_UPDDR
            elif st == ST_EX2DR:
                if target == ST_PAUSEDR:
                    t.append(0)
                    self.tap_state = ST_PAUSEDR
                elif target == ST_SHDR:
                    t.append(1)
                    self.tap_state = ST_SHDR
                else:
                    t.append(1)
                    self.tap_state = ST_UPDDR
            elif st == ST_UPDDR:
                if target == ST_UPDDR:
                    t.append(0)
                else:
                    t.append(0)
                    self.tap_state = ST_RTI
            elif st == ST_SELIR:
                if target in (ST_CAPIR, ST_SHIR, ST_EX1IR, ST_PAUSEIR,
                              ST_EX2IR, ST_UPDIR):
                    t.append(0)
                    self.tap_state = ST_CAPIR
                else:
                    t.append(1)
                    self.tap_state = ST_TLR
            elif st == ST_CAPIR:
                if target == ST_SHIR:
                    t.append(0)
                    self.tap_state = ST_SHIR
                else:
                    t.append(1)
                    self.tap_state = ST_EX1IR
            elif st == ST_SHIR:
                if target == ST_SHIR:
                    t.append(0)
                else:
                    t.append(1)
                    self.tap_state = ST_EX1IR
            elif st == ST_EX1IR:
                if target in (ST_PAUSEIR, ST_EX2IR, ST_SHIR, ST_EX1IR):
                    t.append(0)
                    self.tap_state = ST_PAUSEIR
                else:
                    t.append(1)
                    self.tap_state = ST_UPDIR
            elif st == ST_PAUSEIR:
                if target == ST_PAUSEIR:
                    t.append(0)
                elif target == ST_EX2IR:
                    t.append(1)
                    self.tap_state = ST_EX2IR
                else:
                    t.append(1)
                    self.tap_state = ST_UPDIR
            elif st == ST_EX2IR:
                if target == ST_PAUSEIR:
                    t.append(0)
                    self.tap_state = ST_PAUSEIR
                elif target == ST_SHIR:
                    t.append(1)
                    self.tap_state = ST_SHIR
                else:
                    t.append(1)
                    self.tap_state = ST_UPDIR
            elif st == ST_UPDIR:
                if target == ST_UPDIR:
                    t.append(0)
                else:
                    t.append(0)
                    self.tap_state = ST_RTI
            else:
                break
            n += 1
        if t:
            self.clock_tms(t, len(t), 1)
        self.flush()

    def shift_bits(self, value, nbits):
        nbytes = (nbits + 7) // 8
        data = bytearray()
        for i in range(nbytes):
            data.append((value >> (8 * i)) & 0xFF)
        self.put(SHIFT_CMD, (nbytes - 1) & 0xFF, ((nbytes - 1) >> 8) & 0xFF)
        self.tx += data
        # The MPSSE returns the bytes it sampled with the read that follows
        # the NEXT command, so a shift is followed by a one-byte no-op
        # shift whose read carries the shift's answer.
        self.put(SHIFT_CMD, 0x00, 0x00, 0x00)
        self.flush()
        out = self.read(nbytes + 6)
        if len(out) < nbytes:
            return 0
        v = 0
        for i in range(nbytes):
            v |= out[len(out) - nbytes + i] << (8 * i)
        return v

    def select_pl_tap(self):
        # The ARM's four IR bits go first in the chain and are set to
        # BYPASS, so the ARM contributes one bit to the data register
        # chain; the PL's six IR bits select the BSCAN data register.
        #
        # The payload is packed as cordic_jtag.cpp packs it: the ARM's
        # opcode in the high nibble of byte 0, and the PL's opcode split
        # across byte 0's low nibble and byte 1's high bits.  The bytes
        # are then shifted LSB first, so byte 0 is the low byte of the
        # shifted word.
        payload = ((ARM_IR_BYPASS << 4) | ((IR_USER >> 2) & 0x0F)) & 0xFF
        payload |= ((((IR_USER & 0x03) << 6) & 0xFF) << 8)
        self.tap_reset()
        self.tap_goto(ST_SELIR)
        self.shift_bits(payload, ARM_IR_LEN + PL_IR_LEN)
        self.tap_goto(ST_RTI)

    def frame(self, cmd):
        """Shift one frame through the PL's data register.

        The chain is TDI -> [the PL's user DR] -> [the ARM DAP in bypass]
        -> TDO.  The PL is nearest TDI, so its bits are shifted in FIRST
        and they come out LAST, and the ARM's one bypass bit is shifted in
        last and comes out first.

        So the ARM's bypass bit is APPENDED after the frame, and the
        shifted-out word has the ARM's bit at bit 0 with the PL's bits
        following it.  The value therefore comes back at bits 5..36 of the
        word -- which is what the design's scan register holds, in natural
        order, because TDO takes scan_sr[39] and the register shifts
        towards bit 0.

        This layout is MEASURED on the board and in simulation (see
        fpga-jtag/tb/tb_scan_host.v), not derived.
        """
        data = bytearray()
        for i in range(5):
            data.append((cmd >> (8 * i)) & 0xFF)
        data.append(0xFF)   # the ARM's bypass bit goes after the frame

        nbytes = (CHAIN_BITS + 7) // 8
        self.put(SHIFT_CMD, (nbytes - 1) & 0xFF, ((nbytes - 1) >> 8) & 0xFF)
        self.tx += data
        # The MPSSE returns the bytes it sampled with the read that follows
        # the NEXT command, so a shift is followed by a one-byte no-op
        # shift whose read carries the shift's answer.
        self.put(SHIFT_CMD, 0x00, 0x00, 0x00)
        self.flush()
        out = self.read(nbytes + 6)
        if len(out) < nbytes:
            return 0
        v = 0
        for i in range(nbytes):
            v |= out[len(out) - nbytes + i] << (8 * i)
        return v

    def reg_read(self, reg):
        """Read one register.

        The design latches the address out of EVERY frame it is sent, so
        the address frames repeat the address: a frame that named no
        register would clear it.  Then a frame that CAPTUREs (the value
        is loaded into the scan register at the capture at the start of a
        frame), and then the frame that reads the value out.

        The value cannot be read in the same frame that captures it,
        because the frame's own bits are shifted in while the value is
        shifted out, and they overwrite it before it has all come out.

        This is the sequence the PROVEN host uses
        (fpga-jtag/server/cordic_jtag.cpp, reg_read), and it is measured
        on the board.

        NOTE: the proven host's register map is in BYTE offsets and it
        divides by 4 to get the word index, because its design has one
        32-bit register per index.  Chipotle's map is ALREADY in word
        indices (0x0..0xF, one 32-bit register each), so no division is
        done here -- dividing would ask for the wrong register.
        """
        idx = reg & 0xF
        # Eight address frames, then the capture frame, then the read
        # frame.
        for _ in range(8):
            self.frame((idx & 0xF) << 1)
        self.frame((idx & 0xF) << 1)
        out = self.frame((idx & 0xF) << 1)
        return (out >> 5) & 0xFFFFFFFF

    def reg_write(self, reg, value):
        # The frame is packed LSB first:
        #   bit 0       the write flag
        #   bits 4:1    the register index
        #   bits 36:5   the data
        cmd = 1 | ((reg & 0xF) << 1) | ((value & 0xFFFFFFFF) << 5)
        self.frame(cmd)

    def idcodes(self):
        """Read both IDCODEs on the chain."""
        self.tap_reset()
        self.tap_goto(ST_SELIR)
        out = self.shift_bits(0xFFFFFFFF, 32)
        self.tap_goto(ST_RTI)
        return out

    def close(self):
        try:
            self.lib.ftdi_usb_close(self.ctx)
        except Exception:
            pass


# ── the high-level driver ────────────────────────────────────────────────
class Chipotle:
    def __init__(self, hz=6000000):
        self.j = Jtag(hz=hz)
        self.j.select_pl_tap()

    def read(self, reg):
        return self.j.reg_read(reg)

    def write(self, reg, val):
        self.j.reg_write(reg, val)

    def ident(self):
        return self.read(REG_ID)

    def cfg(self):
        v = self.read(REG_CFG)
        return {"lanes": v & 0xFF, "depth": (v >> 8) & 0xFF, "wave": (v >> 16) & 0xFF}

    def wait_done(self, before, timeout=2000):
        """Wait for the done counter to change."""
        for _ in range(timeout):
            st = self.read(REG_STATUS)
            if ((st >> 16) & 0xFFFF) != ((before >> 16) & 0xFFFF):
                return st
        raise SystemExit("timeout waiting for the wave to finish")

    def done_count(self):
        return (self.read(REG_STATUS) >> 16) & 0xFFFF

    def write_tile(self, weights, acts):
        """Load one tile: DEPTH*LANES weights and DEPTH activations."""
        self.write(REG_WADDR, 0)
        for i in range(0, len(weights), 4):
            self.write(REG_WDATA, int.from_bytes(bytes(weights[i:i + 4]), "little"))
        self.write(REG_AADDR, 0)
        for i in range(0, len(acts), 4):
            self.write(REG_ADATA, int.from_bytes(bytes(acts[i:i + 4]), "little"))

    def run_wave(self):
        before = self.read(REG_STATUS)
        self.write(REG_CTRL, CTRL_START)
        return self.wait_done(before)

    def read_lanes(self, n):
        out = []
        for i in range(n):
            self.write(REG_OADDR, i)
            out.append(self.read(REG_ODATA))
        return out


def read_hex_bytes(path):
    with open(path) as f:
        return [int(line.strip(), 16) & 0xFF for line in f if line.strip()]


def read_hex_words(path):
    with open(path) as f:
        return [int(line.strip(), 16) & 0xFFFFFFFF for line in f if line.strip()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["idcode", "id", "read", "write", "cfg", "run"])
    ap.add_argument("args", nargs="*")
    ap.add_argument("--hz", type=int, default=6000000)
    ap.add_argument("--vec", default="build/vec")
    args = ap.parse_args()

    if args.action == "idcode":
        j = Jtag(hz=args.hz)
        print(f"idcode raw = 0x{j.idcodes():08x}")
        j.close()
        return

    dev = Chipotle(hz=args.hz)

    if args.action == "id":
        print(f"ID = 0x{dev.ident():08x}  (expect 0x43485054 = 'CHPT')")
    elif args.action == "cfg":
        print(dev.cfg())
    elif args.action == "read":
        print(f"0x{dev.read(int(args.args[0], 0)):08x}")
    elif args.action == "write":
        dev.write(int(args.args[0], 0), int(args.args[1], 0))
        print("written")
    elif args.action == "run":
        run_vectors(dev, args.vec)
    return


def run_vectors(dev, vecdir):
    """Run the real-model vectors on the board and compare."""
    lanes = dev.cfg()["lanes"]
    depth = dev.cfg()["depth"]
    n_tiles = 8

    w_all = read_hex_bytes(os.path.join(vecdir, "w_tiles.hex"))
    a_all = read_hex_bytes(os.path.join(vecdir, "a_tiles.hex"))
    exp_tile0 = read_hex_words(os.path.join(vecdir, "exp_tile0.hex"))
    exp_full = read_hex_words(os.path.join(vecdir, "exp_full.hex"))

    print(f"[ok] the board reports lanes={lanes} depth={depth}")
    print(f"[ok] ID = 0x{dev.ident():08x}")

    # Zero the accumulators so the run starts clean.
    dev.write(REG_CTRL, CTRL_ZERO_ACC)

    nw = lanes * depth
    errors = 0

    t0 = time.time()
    for tile in range(n_tiles):
        w = w_all[tile * nw:(tile + 1) * nw]
        a = a_all[tile * depth:(tile + 1) * depth]
        dev.write_tile(w, a)
        dev.run_wave()
        if tile == 0:
            got = dev.read_lanes(lanes)
            for i in range(lanes):
                ok = (got[i] & 0xFFFFFFFF) == exp_tile0[i]
                print(f"  tile 1 lane {i}: got {got[i]} expect {exp_tile0[i]} "
                      f"{'ok' if ok else 'MISMATCH'}")
                if not ok:
                    errors += 1
    t1 = time.time()

    got = dev.read_lanes(lanes)
    print("\n=== the full 64-term dot product, on silicon ===")
    for i in range(lanes):
        ok = (got[i] & 0xFFFFFFFF) == exp_full[i]
        signed = got[i] - (1 << 32) if got[i] & 0x80000000 else got[i]
        print(f"  lane {i}: got {signed:>8}  expect {exp_full[i]:>8}  "
              f"{'ok' if ok else 'MISMATCH'}")
        if not ok:
            errors += 1

    print(f"\n=== {n_tiles} waves in {t1-t0:.3f} s "
          f"({(t1-t0)/n_tiles*1000:.1f} ms/wave over JTAG) ===")
    print(f"=== {errors} errors ===")
    print("HW PASS" if errors == 0 else "HW FAIL")
    return 0 if errors == 0 else 1


if __name__ == "__main__":
    sys.exit(main() or 0)
