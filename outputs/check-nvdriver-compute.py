#!/usr/bin/env python3
"""Validate CUDA execution and time direct peer writes or explicit host staging."""
import ctypes as c
import hashlib
import json
import os
from pathlib import Path
import random
import statistics
import sys
from time import perf_counter

SIZE = 16 * 1024 * 1024
ROUNDS = 5
GPU_BDFS = {"0000:04:00.0", "0000:09:00.0"}
PTX = b"""
.version 6.0
.target sm_70
.address_size 64
.visible .entry copy_xor(.param .u64 src, .param .u64 dst, .param .u32 mask) {
    .reg .u32 %r<6>;
    .reg .u64 %d<6>;
    mov.u32 %r0, %ctaid.x;
    mov.u32 %r1, %ntid.x;
    mov.u32 %r2, %tid.x;
    mad.lo.u32 %r3, %r0, %r1, %r2;
    mul.wide.u32 %d0, %r3, 4;
    ld.param.u64 %d1, [src];
    ld.param.u64 %d2, [dst];
    ld.param.u32 %r4, [mask];
    add.u64 %d3, %d1, %d0;
    add.u64 %d4, %d2, %d0;
    ld.global.u32 %r5, [%d3];
    xor.b32 %r5, %r5, %r4;
    st.global.u32 [%d4], %r5;
    ret;
}
"""
INT, PTR, U64, UINT = c.c_int, c.c_void_p, c.c_uint64, c.c_uint
SIZ, STR = c.c_size_t, c.c_char_p
library = "libcuda.so.1"
if sys.argv[1:] == ["nvdriver"]:
    candidate = (Path(__file__).resolve().parent.parent / "work" / "nvdriver-offscreen"
                 / "libcuda.so.580.196.07-p2p")
    with candidate.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if digest != "6cf709c8cb7719bed6ee2b642ea193b10cb9d2146ac8478d83d3bea9ab95e5cd":
        sys.exit("Unexpected P2P libcuda checksum")
    library = str(candidate)
print(f"CUDA library: {library}", flush=True)
cuda = c.CDLL(library)
results = {"kernel": os.uname().release, "bytes_per_direction": SIZE, "rounds": ROUNDS,
           "devices": [], "peer_caps": {}, "peer_attributes": {}, "measurements": {}}


def bind(name, *args):
    function = getattr(cuda, name)
    function.restype = INT
    function.argtypes = args
    return function


error_name = bind("cuGetErrorName", INT, c.POINTER(STR))
init = bind("cuInit", UINT)
get_count = bind("cuDeviceGetCount", c.POINTER(INT))
get_device = bind("cuDeviceGet", c.POINTER(INT), INT)
get_bdf = bind("cuDeviceGetPCIBusId", PTR, INT, INT)
get_name = bind("cuDeviceGetName", PTR, INT, INT)
ctx_create = bind("cuCtxCreate_v2", c.POINTER(PTR), UINT, INT)
ctx_set = bind("cuCtxSetCurrent", PTR)
ctx_destroy = bind("cuCtxDestroy_v2", PTR)
ctx_sync = bind("cuCtxSynchronize")
module_load = bind("cuModuleLoadData", c.POINTER(PTR), STR)
get_function = bind("cuModuleGetFunction", c.POINTER(PTR), PTR, STR)
alloc = bind("cuMemAlloc_v2", c.POINTER(U64), SIZ)
h2d = bind("cuMemcpyHtoD_v2", U64, PTR, SIZ)
d2h = bind("cuMemcpyDtoH_v2", PTR, U64, SIZ)
caps = bind("cuDeviceCanAccessPeer", c.POINTER(INT), INT, INT)
peer_attribute = bind("cuDeviceGetP2PAttribute", c.POINTER(INT), INT, INT, INT)
enable = bind("cuCtxEnablePeerAccess", PTR, UINT)
launch = bind("cuLaunchKernel", PTR, UINT, UINT, UINT, UINT, UINT, UINT, UINT,
              PTR, c.POINTER(PTR), PTR)


def check(function, *args):
    result = function(*args)
    if result:
        label = STR()
        error_name(result, c.byref(label))
        raise RuntimeError(f"{function.__name__}: {result} {(label.value or b'').decode()}")


class IntegrityError(RuntimeError):
    pass


class GPU:
    def __init__(self, ordinal):
        self.dev = INT()
        self.ctx = PTR()
        self.module = PTR()
        self.kernel = PTR()
        self.src, self.dst = U64(), U64()
        self.host = c.create_string_buffer(SIZE)
        bdf, name = c.create_string_buffer(32), c.create_string_buffer(128)
        check(get_device, c.byref(self.dev), ordinal)
        check(get_bdf, bdf, len(bdf), self.dev)
        check(get_name, name, len(name), self.dev)
        self.bdf = bdf.value.decode()
        self.pattern = random.Random(58019607 + int(self.bdf[5:7], 16)).randbytes(SIZE)
        results["devices"].append({"bdf": self.bdf, "name": name.value.decode(),
                                   "owner": Path(f"/sys/bus/pci/devices/{self.bdf}/driver").resolve().name})
        check(ctx_create, c.byref(self.ctx), 0, self.dev)

    def prepare(self):
        check(ctx_set, self.ctx)
        check(module_load, c.byref(self.module), PTX)
        check(get_function, c.byref(self.kernel), self.module, b"copy_xor")
        check(alloc, c.byref(self.src), SIZE)
        check(alloc, c.byref(self.dst), SIZE)
        check(h2d, self.src, self.pattern, SIZE)

    def write_to(self, destination, mask):
        check(ctx_set, self.ctx)
        args = (PTR * 3)(c.addressof(self.src), c.addressof(destination.dst), c.addressof(mask))
        check(launch, self.kernel, SIZE // 4 // 256, 1, 1, 256, 1, 1, 0, None, args, None)

    def verify(self, expected):
        check(ctx_set, self.ctx)
        check(d2h, self.host, self.dst, SIZE)
        if self.host.raw != expected:
            raise IntegrityError(f"byte mismatch on {self.bdf}")


def measure(pairs, staged=False):
    timings = []
    staging = [c.create_string_buffer(SIZE) for _ in pairs] if staged else []
    for round_id in range(ROUNDS + 1):
        mask = UINT(0x01010101 * (round_id + 1))
        start = perf_counter()
        for i, (src, dst) in enumerate(pairs):
            if staged:
                check(ctx_set, src.ctx)
                check(d2h, staging[i], src.src, SIZE)
                check(ctx_set, dst.ctx)
                check(h2d, dst.dst, staging[i], SIZE)
            else:
                src.write_to(dst, mask)
        for src, dst in pairs:
            check(ctx_set, dst.ctx if staged else src.ctx)
            check(ctx_sync)
        elapsed = perf_counter() - start
        for src, dst in pairs:
            expected = src.pattern if staged else src.pattern.translate(
                bytes(i ^ (round_id + 1) for i in range(256)))
            dst.verify(expected)
        if round_id:
            timings.append(elapsed)
    return {"median_GB_s": round(SIZE * len(pairs) / statistics.median(timings) / 1e9, 3),
            "times_ms": [round(t * 1000, 3) for t in timings],
            "verified_bytes": SIZE * len(pairs) * (ROUNDS + 1)}


def main():
    mode = sys.argv[1] if len(sys.argv) == 2 else "stock"
    if mode not in {"stock", "nvdriver"}:
        raise RuntimeError("usage: check-nvdriver-compute.py [stock|nvdriver]")
    results["mode"] = mode
    owner = "nvidia_rs" if mode == "nvdriver" else "nvidia"
    for bdf in GPU_BDFS:
        if Path(f"/sys/bus/pci/devices/{bdf}/driver").resolve().name != owner:
            raise RuntimeError(f"{bdf}: expected PCI driver {owner}")
    check(init, 0)
    count = INT()
    check(get_count, c.byref(count))
    if count.value != 2:
        raise RuntimeError(f"expected two CUDA devices, got {count.value}")
    gpus = []
    measurements = results["measurements"]
    try:
        for i in range(count.value):
            gpus.append(GPU(i))
        if {gpu.bdf for gpu in gpus} != GPU_BDFS:
            raise RuntimeError("unexpected CUDA PCI devices")
        for gpu in gpus:
            gpu.prepare()
            measurements[f"local:{gpu.bdf}"] = measure([(gpu, gpu)])
        a, b = gpus
        direct = []
        for src, dst in [(a, b), (b, a)]:
            path = f"{src.bdf}->{dst.bdf}"
            can = INT()
            check(caps, c.byref(can), src.dev, dst.dev)
            results["peer_caps"][path] = bool(can.value)
            attributes = {}
            for attribute, label in [(1, "performance_rank"), (2, "access_supported"),
                                     (3, "native_atomics_supported")]:
                value = INT()
                rc = peer_attribute(c.byref(value), attribute, src.dev, dst.dev)
                attributes[label] = {"status": rc, "value": value.value if rc == 0 else None}
            results["peer_attributes"][path] = attributes
            check(ctx_set, src.ctx)
            print(f"cuCtxEnablePeerAccess {path}", file=sys.stderr, flush=True)
            enable_rc = enable(dst.ctx, 0)
            error = STR()
            error_name(enable_rc, c.byref(error))
            attributes["enable"] = {"status": enable_rc, "name": (error.value or b"").decode()}
            if enable_rc == 0:
                try:
                    measurements[f"direct_write:{path}"] = measure([(src, dst)])
                except IntegrityError as exc:
                    measurements[f"direct_write:{path}"] = {"error": str(exc)}
                    print(f"{path}: {exc}", file=sys.stderr, flush=True)
                    continue
                direct.append((src, dst))
        if len(direct) == 2:
            measurements["direct_write:simultaneous"] = measure(direct)
        results["bidirectional_p2p_passed"] = len(direct) == 2
        for src, dst in [(a, b), (b, a)]:
            path = f"{src.bdf}->{dst.bdf}"
            measurements[f"pageable_host:{path}"] = measure([(src, dst)], staged=True)
        return 2 if mode == "nvdriver" and len(direct) != 2 else 0
    finally:
        for gpu in reversed(gpus):
            if gpu.ctx:
                ctx_destroy(gpu.ctx)


if __name__ == "__main__":
    try:
        status = main()
    except RuntimeError as exc:
        results["error"] = str(exc)
        status = 1
    print(json.dumps(results, indent=2))
    sys.exit(status)
