import ctypes as c
import sys
cuda=c.CDLL(sys.argv[1])
def call(fn,*args):
    rc=getattr(cuda,fn)(*args)
    if rc: raise RuntimeError((fn,rc))
print(sys.argv[1],flush=True)
call("cuInit",0)
n=c.c_int()
call("cuDeviceGetCount",c.byref(n))
assert n.value==2,n.value
for a,b in [(0,1),(1,0)]:
    value=c.c_int()
    call("cuDeviceCanAccessPeer",c.byref(value),a,b)
    print(a,b,value.value,flush=True)
