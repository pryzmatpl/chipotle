# SPDX-License-Identifier: Apache-2.0
#!/usr/bin/env python3
"""
extract_weights.py -- pull INT8 weights out of a HuggingFace .bin (torch zip)
without torch, using only numpy + the stdlib pickle opcode disassembler.

Why this exists
---------------
The container has numpy but no torch, and the FPGA lane only proves
anything if it runs REAL weights from a REAL model.  A torch checkpoint is
a ZIP whose `data.pkl` is a pickle that references tensor storage by key.

How it works
------------
`pickletools.genops` gives the opcode stream without executing it.  We
run a small stack machine over it:

  * BINPERSID pops a persistent-id tuple ('storage', <Type>, key, loc,
    numel) and yields a Storage record -- no code is executed and torch
    is never imported.
  * REDUCE with `torch._utils._rebuild_tensor_v2` yields a Tensor record
    (storage, offset, size, stride).
  * SETITEMS on the outer dict binds each tensor to its parameter name.

The storage bytes live in a sibling zip entry named by the key; the
tensor is then a numpy view over that buffer at (offset, size, stride).

Output: an .npz with every tensor, plus a .index.json and (with --quant)
a .scales.json holding the per-tensor symmetric INT8 scales.
"""
import io
import json
import os
import pickle
import pickletools
import sys
import zipfile

import numpy as np

# torch storage class name -> (numpy dtype, itemsize)
DTYPES = {
    "FloatStorage": (np.float32, 4),
    "DoubleStorage": (np.float64, 8),
    "HalfStorage": (np.float16, 2),
    "LongStorage": (np.int64, 8),
    "IntStorage": (np.int32, 4),
    "ShortStorage": (np.int16, 2),
    "CharStorage": (np.int8, 1),
    "ByteStorage": (np.uint8, 1),
    "BoolStorage": (np.bool_, 1),
    "BFloat16Storage": (None, 2),
}

MARK = object()  # pickle stack marker


class Storage:
    __slots__ = ("key", "cls", "numel")

    def __init__(self, key, cls, numel):
        self.key = key
        self.cls = cls
        self.numel = numel


class Tensor:
    __slots__ = ("storage", "offset", "size", "stride")

    def __init__(self, storage, offset, size, stride):
        self.storage = storage
        self.offset = offset
        self.size = tuple(size)
        self.stride = tuple(stride)


class Global:
    """A GLOBAL opcode's module.name, kept as data (never called)."""

    __slots__ = ("name",)

    def __init__(self, name):
        self.name = name


def _pop_mark(stack):
    items = []
    while stack:
        v = stack.pop()
        if v is MARK:
            break
        items.append(v)
    items.reverse()
    return items


def parse_pickle(data: bytes):
    """Return (storages, tensors) recovered from a torch pickle."""
    storages = {}
    tensors = {}
    stack = []
    memo = {}

    def do_persistent(pid):
        # pid = ('storage', StorageType, key, location, numel)
        if not (isinstance(pid, tuple) and len(pid) >= 5 and pid[0] == "storage"):
            return None
        cls = pid[1]
        if isinstance(cls, Global):
            # GLOBAL carries "module name" (space separated); torch writes
            # 'torch FloatStorage', so the class name is the last token.
            cls_name = cls.name.rsplit(" ", 1)[-1]
        else:
            cls_name = getattr(cls, "__name__", str(cls))
        key = pid[2]
        numel = pid[4]
        st = Storage(key, cls_name, numel)
        storages[key] = st
        return st

    for op, arg, _pos in pickletools.genops(data):
        name = op.name

        if name in ("PROTO", "FRAME", "MEMOIZE", "STOP", "POP", "POP_MARK", "EXT1", "EXT2", "EXT4", "NEXT_BUFFER"):
            if name == "POP_MARK":
                _pop_mark(stack)
            continue

        if name == "MARK":
            stack.append(MARK)
        elif name == "BINPERSID" or name == "PERSID":
            stack.append(do_persistent(stack.pop()))
        elif name == "BINPUT" or name == "LONG_BINPUT":
            memo[arg] = stack[-1] if stack else None
        elif name == "BINGET" or name == "LONG_BINGET":
            stack.append(memo.get(arg))
        elif name in ("BINUNICODE", "SHORT_BINUNICODE", "UNICODE", "BINSTRING", "SHORT_BINSTRING", "STRING", "BINBYTES", "SHORT_BINBYTES"):
            stack.append(arg)
        elif name in ("BININT", "BININT1", "BININT2", "LONG1", "LONG4", "INT"):
            stack.append(arg)
        elif name in ("BINFLOAT", "FLOAT"):
            stack.append(arg)
        elif name == "NONE":
            stack.append(None)
        elif name == "NEWTRUE":
            stack.append(True)
        elif name == "NEWFALSE":
            stack.append(False)
        elif name == "EMPTY_TUPLE":
            stack.append(())
        elif name == "EMPTY_LIST":
            stack.append([])
        elif name == "EMPTY_DICT":
            stack.append({})
        elif name == "EMPTY_SET":
            stack.append(set())
        elif name == "GLOBAL":
            stack.append(Global(arg))
        elif name == "STACK_GLOBAL":
            # pops module and name
            n = stack.pop()
            m = stack.pop()
            stack.append(Global(f"{m}.{n}"))
        elif name == "TUPLE":
            stack.append(tuple(_pop_mark(stack)))
        elif name == "TUPLE1":
            stack.append((stack.pop(),))
        elif name == "TUPLE2":
            b = stack.pop()
            a = stack.pop()
            stack.append((a, b))
        elif name == "TUPLE3":
            c = stack.pop()
            b = stack.pop()
            a = stack.pop()
            stack.append((a, b, c))
        elif name == "LIST":
            stack.append(list(_pop_mark(stack)))
        elif name == "DICT":
            items = _pop_mark(stack)
            stack.append({items[i]: items[i + 1] for i in range(0, len(items) - 1, 2)})
        elif name == "SETITEM":
            v = stack.pop()
            k = stack.pop()
            d = stack[-1]
            d[k] = v
        elif name == "SETITEMS":
            items = _pop_mark(stack)
            d = stack[-1]
            for i in range(0, len(items) - 1, 2):
                d[items[i]] = items[i + 1]
        elif name == "APPEND":
            v = stack.pop()
            stack[-1].append(v)
        elif name == "APPENDS":
            items = _pop_mark(stack)
            stack[-1].extend(items)
        elif name == "BUILD":
            state = stack.pop()
            obj = stack[-1]
            # torch's outer dict is built this way; harvest it.
            if isinstance(state, dict) and isinstance(obj, dict):
                for k, v in state.items():
                    if isinstance(v, Tensor):
                        tensors[k] = v
            if isinstance(obj, dict):
                for k, v in obj.items():
                    if isinstance(v, Tensor):
                        tensors[k] = v
        elif name == "REDUCE":
            args = stack.pop()
            func = stack.pop()
            if isinstance(func, Global) and func.name.endswith("_rebuild_tensor_v2"):
                storage, offset, size, stride = args[0], args[1], args[2], args[3]
                if isinstance(storage, Storage):
                    stack.append(Tensor(storage, offset, size, stride))
                else:
                    stack.append(None)
            elif isinstance(func, Global) and func.name.endswith("_rebuild_parameter"):
                stack.append(stack.pop())  # unwrap: the data is on the stack
            elif isinstance(func, Global) and func.name.endswith("OrderedDict"):
                stack.append({})  # ordered dict placeholder
            else:
                stack.append(None)
        elif name == "NEWOBJ" or name == "NEWOBJ_EX":
            cls = stack.pop()
            args = stack.pop()
            stack.append(None)
        elif name == "OBJ":
            stack.pop()  # class
            stack.pop()  # args
            stack.append(None)
        elif name == "INST":
            stack.pop()
            stack.pop()
            stack.append(None)
        elif name == "REDUCE_NEWOBJ":
            pass
        else:
            # Unknown opcode: ignore, but keep the stream aligned.
            pass

    # torch's checkpoint pickles the outer parameter dict with EMPTY_DICT
    # followed by one SETITEMS at the very end -- there is no BUILD for
    # it.  So the dict holding the named tensors is still on the stack.
    # Harvest every dict on the stack that carries Tensor values.
    for v in stack:
        if isinstance(v, dict):
            for k, t in v.items():
                if isinstance(t, Tensor):
                    tensors[k] = t

    return storages, tensors


def _zip_member(z, key):
    """Find the zip entry holding a storage's bytes."""
    if key in z.namelist():
        return key
    base = os.path.basename(key)
    for n in z.namelist():
        if n == base or n.endswith("/" + base) or n.endswith("/" + key):
            return n
    return None


def load_tensors(path):
    z = zipfile.ZipFile(path)
    pkl_name = None
    for n in z.namelist():
        if n.endswith("data.pkl"):
            pkl_name = n
            break
    if pkl_name is None:
        raise SystemExit(f"no data.pkl inside {path}")

    storages, tensors = parse_pickle(z.read(pkl_name))

    out = {}
    for name, t in tensors.items():
        if t.storage is None:
            continue
        np_dt, _ = DTYPES.get(t.storage.cls, (None, None))
        if np_dt is None:
            continue
        member = _zip_member(z, t.storage.key)
        if member is None:
            continue
        raw = z.read(member)
        arr = np.frombuffer(raw, dtype=np_dt)
        need = t.offset + int(np.prod(t.size)) if t.size else t.offset
        if arr.size < need:
            continue
        try:
            if t.stride and len(t.stride) == len(t.size):
                view = np.lib.stride_tricks.as_strided(
                    arr[t.offset:],
                    shape=t.size,
                    strides=tuple(s * arr.itemsize for s in t.stride),
                )
                out[name] = np.array(view)
            else:
                out[name] = arr[t.offset:t.offset + int(np.prod(t.size))].reshape(t.size)
        except Exception as exc:  # noqa: BLE001
            print(f"[warn] {name}: {exc}", file=sys.stderr)
    return out


def quantise_symmetric(a):
    """Per-tensor symmetric INT8: q = round(a/scale), scale = max|a|/127."""
    amax = float(np.max(np.abs(a))) if a.size else 0.0
    scale = (amax / 127.0) if amax > 0.0 else 1.0
    q = np.clip(np.round(a / scale), -127, 127).astype(np.int8)
    return q, scale


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    flags = {a for a in sys.argv[1:] if a.startswith("--")}
    if not args:
        raise SystemExit("usage: extract_weights.py <model.bin> [out.npz] [--quant]")
    src = args[0]
    dst = args[1] if len(args) > 1 else src + ".npz"

    tensors = load_tensors(src)
    if not tensors:
        raise SystemExit(f"no tensors recovered from {src}")
    print(f"[ok] recovered {len(tensors)} tensors from {src}")
    index = {}
    for name in sorted(tensors):
        a = tensors[name]
        print(f"  {name:<62} {str(a.shape):<18} {a.dtype}")
        index[name] = {"shape": list(a.shape), "dtype": str(a.dtype)}

    if "--quant" in flags:
        q, scales = {}, {}
        for name, a in tensors.items():
            if a.dtype != np.float32 or a.ndim == 0:
                continue
            qi, sc = quantise_symmetric(a)
            q[name] = qi
            scales[name] = sc
        np.savez(dst, **q)
        with open(dst + ".scales.json", "w") as f:
            json.dump(scales, f, indent=1)
        print(f"[ok] quantised {len(q)} tensors -> {dst}")
    else:
        np.savez(dst, **tensors)

    with open(dst + ".index.json", "w") as f:
        json.dump(index, f, indent=1)


if __name__ == "__main__":
    main()
