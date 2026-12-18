# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env python3
"""
golden_model.py -- the reference implementation of the Chipotle NPU.

This is the SPEC: the RTL must reproduce these numbers exactly (or within
the stated tolerance) on the same inputs.  It runs on numpy only, so it is
the same code the FPGA lane's host compares against.

The model is a slice of TinyStories-1M (GPT-Neo, 8 layers, d_model=64).
The FPGA block implements the parts of it that are compute-bound:

  * the MLP:  h = gelu(x @ W_fc + b_fc) ; out = h @ W_proj + b_proj
  * the attention projections: q, k, v = x @ W_q/k/v
  * the output projection

and it does NOT implement softmax, the KV cache, or the residual stream.
Those stay on the host.  The block is a GEMM engine, not a whole model.

See CHIPE-DESIGN.md for the architecture and the proof obligations.
"""
import json
import sys

import numpy as np

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from extract_weights import load_tensors  # noqa: E402


def gelu_new(x):
    """GPT-Neo's gelu_new: 0.5*x*(1+tanh(sqrt(2/pi)*(x+0.044715x^3)))."""
    return 0.5 * x * (1.0 + np.tanh(np.sqrt(2.0 / np.pi) * (x + 0.044715 * x**3)))


def dequant(q, scale):
    return q.astype(np.float32) * scale


def load_model(bin_path, scales_path):
    """Return {name: float32 array} for the tensors the block needs."""
    t = load_tensors(bin_path)
    scales = json.load(open(scales_path))
    out = {}
    for name, a in t.items():
        if a.dtype != np.float32 or a.ndim == 0:
            continue
        out[name] = a
    return out, scales


def main():
    if len(sys.argv) < 3:
        raise SystemExit("usage: golden_model.py <model.bin> <scales.json> [--dump]")
    binp, scp = sys.argv[1], sys.argv[2]
    tensors, scales = load_model(binp, scp)

    # Which layer do we exercise?  Layer 0 is the simplest: the input
    # embedding is not needed for a GEMM test.
    L = 0
    pfx = f"transformer.h.{L}."

    names = {
        "wq": pfx + "attn.attention.q_proj.weight",
        "wk": pfx + "attn.attention.k_proj.weight",
        "wv": pfx + "attn.attention.v_proj.weight",
        "wo": pfx + "attn.attention.out_proj.weight",
        "wfc": pfx + "mlp.c_fc.weight",
        "bfc": pfx + "mlp.c_fc.bias",
        "wproj": pfx + "mlp.c_proj.weight",
        "bproj": pfx + "mlp.c_proj.bias",
    }
    for k, v in names.items():
        if v not in tensors:
            raise SystemExit(f"missing {v}")
        print(f"{k:<6} {v:<58} {tensors[v].shape}")

    # A deterministic input so the run is reproducible.
    rng = np.random.default_rng(0xC1C0)
    x = (rng.standard_normal((64,)) * 0.5).astype(np.float32)

    # Quantise the input the same way the hardware does: per-tensor
    # symmetric INT8.
    amax = float(np.max(np.abs(x)))
    xs = (amax / 127.0) if amax > 0 else 1.0
    xq = np.clip(np.round(x / xs), -127, 127).astype(np.int8)

    print(f"\ninput scale = {xs:.8f}")

    def gemm_int8(aq, bq, sa, sb):
        """The block's arithmetic: int8 x int8 -> int32, then scale back."""
        acc = aq.astype(np.int32) @ bq.astype(np.int32)
        return acc.astype(np.float32) * sa * sb

    results = {}

    # ---- the MLP ------------------------------------------------------
    wfc_q = np.clip(np.round(tensors[names["wfc"]] / scales[names["wfc"]]), -127, 127).astype(np.int8)
    bfc_q = np.clip(np.round(tensors[names["bfc"]] / scales[names["bfc"]]), -127, 127).astype(np.int8)
    fc_acc = xq.astype(np.int32) @ wfc_q.astype(np.int32).T
    fc_deq = fc_acc.astype(np.float32) * xs * scales[names["wfc"]]
    fc_bias = dequant(bfc_q, scales[names["bfc"]])
    fc_pre = fc_deq + fc_bias
    h = gelu_new(fc_pre)
    results["fc_pre"] = fc_pre
    results["h"] = h

    wproj_q = np.clip(np.round(tensors[names["wproj"]] / scales[names["wproj"]]), -127, 127).astype(np.int8)
    bproj_q = np.clip(np.round(tensors[names["bproj"]] / scales[names["bproj"]]), -127, 127).astype(np.int8)
    proj_acc = h_q.astype(np.int32) @ wproj_q.astype(np.int32).T if False else None

    # The intermediate activation is NOT an int8 tensor in the checkpoint:
    # the block quantises it on the fly, with its own scale.
    hamax = float(np.max(np.abs(h)))
    hs = (hamax / 127.0) if hamax > 0 else 1.0
    hq = np.clip(np.round(h / hs), -127, 127).astype(np.int8)
    proj_acc = hq.astype(np.int32) @ wproj_q.astype(np.int32).T
    proj_deq = proj_acc.astype(np.float32) * hs * scales[names["wproj"]]
    proj_bias = dequant(bproj_q, scales[names["bproj"]])
    results["proj"] = proj_deq + proj_bias

    # ---- the attention projections -----------------------------------
    for tag, wname in (("q", "wq"), ("k", "wk"), ("v", "wv"), ("o", "wo")):
        n = names[wname]
        wq = np.clip(np.round(tensors[n] / scales[n]), -127, 127).astype(np.int8)
        acc = xq.astype(np.int32) @ wq.astype(np.int32).T
        results[tag] = acc.astype(np.float32) * xs * scales[n]

    # ---- report -------------------------------------------------------
    print("\n=== golden results (layer 0) ===")
    for k in ("fc_pre", "h", "proj", "q", "k", "v", "o"):
        v = results[k]
        print(f"{k:<8} shape={str(v.shape):<10} first8={np.array2string(v[:8], precision=5)}")
        print(f"         checksum={float(v.astype(np.float64).sum()):.5f}  absmax={float(np.abs(v).max()):.6f}")

    if "--dump" in sys.argv:
        out = sys.argv[sys.argv.index("--dump") + 1]
        payload = {}
        for k, v in results.items():
            payload[k] = v.astype(np.float32)
        np.savez(out, **payload)
        print(f"\n[ok] wrote {out}")


if __name__ == "__main__":
    main()
