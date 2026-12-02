import ctypes as c
from itertools import permutations
cuda = c.CDLL("libcuda.so.1")
print("cuInit", cuda.cuInit(0))
count = c.c_int()
print("cuDeviceGetCount", cuda.cuDeviceGetCount(c.byref(count)), count.value)
devices = []
for i in range(count.value):
    device = c.c_int()
    if cuda.cuDeviceGet(c.byref(device), i) == 0:
        devices.append(device.value)
for src, dst in permutations(devices, 2):
    can = c.c_int(-1)
    rc = cuda.cuDeviceCanAccessPeer(c.byref(can), src, dst)
    print(f"{src}->{dst}: rc={rc}, can={can.value}")
error = c.c_char_p()
cuda.cuGetErrorName(704, c.byref(error))
print("CUDA enum 704:", error.value.decode())
