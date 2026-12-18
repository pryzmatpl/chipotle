# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env python3
"""
make_vectors.py -- build the simulation and hardware vectors for the
Chipotle NPU from a REAL model.

The point of the whole exercise is that the hardware runs real weights, not
a toy.  So the vectors come from TinyStories-1M (GPT-Neo, 8 layers,
d_model=64), layer 0, and they exercise the SAME arithmetic the chip does:

  * the MLP's up-projection  W_fc : (256, 64)   x @ W_fc.T
  * the attention projections W_q/k/v : (64, 64)

The chip's array is DEPTH=8 reduction elements by LANES=8 output channels.
d_model=64, so one output channel needs EIGHT tiles of 8 reduction
elements, and the chip ACCUMULATES them into the same lane accumulator --
which is exactly the behaviour the hardware has, and exactly what a real
layer needs.

So the full 64-term dot product is produced by eight waves, and the final
lane accumulator is the layer's real output.

Files written (all in --out, default build/vec):
  w_tiles.hex    the eight tiles of weights, tile-major, each tile
                 DEPTH*LANES bytes: for reduction element k, the LANES
                 weights of lanes 0..LANES-1, then the next k.
  a_tiles.hex    the eight tiles of activations, eight bytes each.
  exp_full.hex   the expected INT32 accumulator after all eight tiles:
                 the true 64-term dot product, one value per lane.
  exp_tile0.hex  the expected INT32 accumulator after the FIRST tile only.
  scales.json    the quantisation scales, for the float cross-check.
"""
import argparse
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from extract_weights import load_tensors  # noqa: E402

LANES = 4
DEPTH = 8
D_MODEL = 64
N_TILES = D_MODEL // DEPTH  # 8 tiles of 8 reduction elements


def quantise_symmetric(a):
    amax = float(np.max(np.abs(a))) if a.size else 0.0
    scale = (amax / 127.0) if amax > 0.0 else 1.0
    q = np.clip(np.round(a / scale), -127, 127).astype(np.int8)
    return q, scale


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("model_bin")
    ap.add_argument("--out", default="build/vec")
    ap.add_argument("--layer", type=int, default=0)
    args = ap.parse_args()

    os.makedirs(args.out, exist_ok=True)
    t = load_tensors(args.model_bin)
    pfx = f"transformer.h.{args.layer}."

    w_fc = t[pfx + "mlp.c_fc.weight"]          # (256, 64)  [out, in]
    w_q = t[pfx + "attn.attention.q_proj.weight"]  # (64, 64) [out, in]
    print(f"[ok] W_fc {w_fc.shape}  W_q {w_q.shape}")

    # The input vector: deterministic, and in the model's own input space.
    rng = np.random.default_rng(0xC1C0)
    x = (rng.standard_normal(D_MODEL) * 0.5).astype(np.float32)
    xq, xs = quantise_symmetric(x)
    print(f"[ok] input scale {xs:.8f}  (max|x| = {np.max(np.abs(x)):.5f})")

    # Quantise the weight matrix.
    w_fc_q, w_fc_s = quantise_symmetric(w_fc)
    w_q_q, w_q_s = quantise_symmetric(w_q)

    # ---- the tiles -----------------------------------------------------
    # For the MLP up-projection, lane l is output channel l, and the
    # reduction element k is input channel k.
    w_tiles = []
    a_tiles = []
    for tile in range(N_TILES):
        k0 = tile * DEPTH
        # The tile's weights, reduction-major: k0's LANES weights, then
        # k0+1's, and so on.
        tile_w = np.zeros((DEPTH, LANES), dtype=np.int8)
        for l in range(LANES):
            for k in range(DEPTH):
                tile_w[k, l] = w_fc_q[l, k0 + k]
        w_tiles.append(tile_w)
        a_tiles.append(xq[k0:k0 + DEPTH].copy())

    # The expected accumulators.
    #  * after tile 0 only
    exp_tile0 = np.zeros(LANES, dtype=np.int64)
    for l in range(LANES):
        exp_tile0[l] = sum(int(a_tiles[0][k]) * int(w_tiles[0][k, l]) for k in range(DEPTH))
    #  * after all eight tiles: the true 64-term dot product
    exp_full = np.zeros(LANES, dtype=np.int64)
    for l in range(LANES):
        exp_full[l] = sum(int(xq[k]) * int(w_fc_q[l, k]) for k in range(D_MODEL))

    # Also the attention projection, for a second geometry (64x64 -> the
    # same tile structure, but with the whole 64x64 matrix).
    exp_q = np.zeros(LANES, dtype=np.int64)
    for l in range(LANES):
        exp_q[l] = sum(int(xq[k]) * int(w_q_q[l, k]) for k in range(D_MODEL))

    # ---- write the files ------------------------------------------------
    def write_bytes(path, data):
        with open(path, "w") as f:
            for b in data:
                f.write(f"{int(b) & 0xFF:02x}\n")

    def write_ints(path, data):
        with open(path, "w") as f:
            for v in data:
                f.write(f"{int(v) & 0xFFFFFFFF:08x}\n")

    wt = np.concatenate([t.reshape(-1) for t in w_tiles])
    at = np.concatenate([t.reshape(-1) for t in a_tiles])
    write_bytes(os.path.join(args.out, "w_tiles.hex"), wt)
    write_bytes(os.path.join(args.out, "a_tiles.hex"), at)
    write_ints(os.path.join(args.out, "exp_full.hex"), exp_full)
    write_ints(os.path.join(args.out, "exp_tile0.hex"), exp_tile0)
    write_ints(os.path.join(args.out, "exp_q.hex"), exp_q)

    with open(os.path.join(args.out, "scales.json"), "w") as f:
        json.dump({"x": xs, "w_fc": w_fc_s, "w_q": w_q_s,
                   "layer": args.layer}, f, indent=1)

    # The float reference, so the host can compare the rescaled integer
    # against the model's own float arithmetic.
    ref_fp32 = x.astype(np.float32) @ w_fc[:LANES].T.astype(np.float32)
    with open(os.path.join(args.out, "ref_fp32.npy"), "wb") as f:
        np.save(f, ref_fp32)

    print(f"[ok] wrote vectors to {args.out}")
    print(f"     expected full accumulators: {list(map(int, exp_full))}")
    print(f"     expected after tile 0:       {list(map(int, exp_tile0))}")
    print(f"     fp32 reference:              {np.array2string(ref_fp32, precision=6)}")

    # The error the integer path introduces, once rescaled.  This is the
    # number the design doc quotes.
    deq = exp_full.astype(np.float32) * xs * w_fc_s
    err = np.abs(deq - ref_fp32)
    print(f"     max abs error vs fp32: {err.max():.6f}  "
          f"(max|ref| = {np.abs(ref_fp32).max():.6f})")
    cos = float(np.dot(deq, ref_fp32) / (np.linalg.norm(deq) * np.linalg.norm(ref_fp32)))
    print(f"     cosine similarity: {cos:.8f}")


if __name__ == "__main__":
    main()
