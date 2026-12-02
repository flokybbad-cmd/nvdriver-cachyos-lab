#!/usr/bin/env python3
import ctypes as c
import sys

cuda = c.CDLL("libcuda.so.1")

def call(name, *args):
    rc = getattr(cuda, name)(*args)
    if rc:
        raise RuntimeError(f"{name}: CUDA status {rc}")

def cleanup(name, *args):
    original = sys.exception()
    try:
        call(name, *args)
    except RuntimeError as exc:
        if original is None:
            raise
        original.add_note(f"cleanup: {exc}")

def verify(bdf):
    device, context = c.c_int(), c.c_void_p()
    call("cuDeviceGetByPCIBusId", c.byref(device), bdf.encode())
    call("cuCtxCreate_v2", c.byref(context), 0, device)
    try:
        pointer = c.c_uint64()
        call("cuMemAllocManaged", c.byref(pointer), c.c_size_t(4096), 1)
        print(f"{bdf}: managed VA={pointer.value:#x}, bytes=4096", flush=True)
        try:
            call("cuMemsetD8_v2", pointer, 0x5a, c.c_size_t(4096))
            call("cuCtxSynchronize")
            if c.string_at(pointer.value, 4096) != bytes([0x5a])*4096:
                raise RuntimeError("managed page readback differs")
        finally:
            cleanup("cuMemFree_v2", pointer)
    finally:
        cleanup("cuCtxDestroy_v2", context)

call("cuInit", 0)
verify(sys.argv[1])
print(f"{sys.argv[1]} UVM managed page PASS")
