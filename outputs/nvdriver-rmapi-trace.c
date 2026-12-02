#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/uio.h>
#include <unistd.h>

static int (*next_ioctl)(int, unsigned long, ...);

__attribute__((constructor)) static void initialize(void)
{
    next_ioctl = dlsym(RTLD_NEXT, "ioctl");
}

static int sample(const void *argument, uint32_t *words, size_t count)
{
    struct iovec local = {words, count * sizeof(*words)};
    struct iovec remote = {(void *)argument, local.iov_len};
    return process_vm_readv(getpid(), &local, 1, &remote, 1, 0) == (ssize_t)local.iov_len;
}

static void trace_matrix(const uint32_t control[12])
{
    uint64_t params = control[4] | ((uint64_t)control[5] << 32);
    uint32_t data[338];
    if (control[6] < sizeof(data) || !sample((void *)(uintptr_t)params, data, 338))
        return;
    unsigned rows = data[0], columns = data[1] ? data[1] : rows;
    if (!rows || rows > 8 || columns > 8)
        return;
    unsigned group_b = data[1] ? 10 : 2;
    for (unsigned a = 0; a < rows; ++a) {
        for (unsigned b = 0; b < columns; ++b) {
            unsigned index = a * 8 + b;
            fprintf(stderr,
                    "RM matrix gpuA=%#x gpuB=%#x caps=%#x a2bReadCE=%#x a2bWriteCE=%#x b2aReadCE=%#x b2aWriteCE=%#x\n",
                    data[2+a], data[group_b+b], data[18+index], data[82+index],
                    data[146+index], data[210+index], data[274+index]);
        }
    }
}

static unsigned long long heap_u64(const uint32_t *data, unsigned word)
{
    return (unsigned long long)data[word] | ((unsigned long long)data[word + 1] << 32);
}

static void trace_heap_alloc(const uint32_t *input, const uint32_t *output)
{
    if (input[2] != 2)
        return;
    fprintf(stderr,
            "RM ALLOC_SIZE owner=%#x handle=%#x type=%#x flags=%#x attr=%#x attr2=%#x "
            "format=%#x size=%llu align=%llu offset=%#llx range=%#llx..%#llx "
            "out_handle=%#x out_attr=%#x out_attr2=%#x out_format=%#x out_size=%llu "
            "out_align=%llu out_offset=%#llx out_limit=%#llx\n",
            input[10], input[11], input[12], input[13], input[14], input[36], input[15],
            heap_u64(input, 22), heap_u64(input, 24), heap_u64(input, 26),
            heap_u64(input, 32), heap_u64(input, 34),
            output[11], output[14], output[36], output[15], heap_u64(output, 22),
            heap_u64(output, 24), heap_u64(output, 26), heap_u64(output, 28));
}

static void trace_uvm(int fd, unsigned long request, uintptr_t argument, int rc)
{
    unsigned offset;
    switch (request) {
    case 0x19: offset = 0x1c; break;  /* REGISTER_GPU_VASPACE */
    case 0x1d: case 0x1e: offset = 0x20; break; /* ENABLE/DISABLE_PEER_ACCESS */
    case 0x21: offset = 0x242c; break; /* MAP_EXTERNAL_ALLOCATION */
    case 0x25: offset = 0x24; break;  /* REGISTER_GPU */
    default: return;
    }
    char path[64], target[256];
    snprintf(path, sizeof(path), "/proc/self/fd/%d", fd);
    ssize_t n = readlink(path, target, sizeof(target) - 1);
    if (n < 0) return;
    target[n] = 0;
    if (!strstr(target, "nvidia-uvm") && !strstr(target, "nvidia-rs-uvm")) return;
    uint32_t status;
    if (!rc && sample((void *)(argument + offset), &status, 1))
        fprintf(stderr, "UVM request=%#lx status=%#x\n", request, status);
    else
        fprintf(stderr, "UVM request=%#lx rc=%d status=unavailable\n", request, rc);
}

/* On this x86-64 host the optional third ioctl argument is in the same register. */
int trace_ioctl(int fd, unsigned long request, uintptr_t argument) __asm__("ioctl");
int trace_ioctl(int fd, unsigned long request, uintptr_t argument)
{
    int original_errno = errno;
    unsigned nr = _IOC_NR(request), size = _IOC_SIZE(request);
    int rm = _IOC_TYPE(request) == 'F';
    int control = nr == 0x2a && size == 32;
    int alloc = nr == 0x2b && (size == 32 || size == 48);
    uint32_t before[12], after[12], heap_before[46], heap_after[46];
    int heap = rm && nr == 0x4a && size == 184 &&
        sample((void *)argument, heap_before, 46);
    size_t words = size / 4;
    int decode = rm && (control || alloc) && sample((void *)argument, before, words);
    errno = original_errno;
    int rc = next_ioctl(fd, request, argument);
    int saved = errno;
    if (decode && sample((void *)argument, after, words)) {
        unsigned index = control ? 2 : 3;
        unsigned status = control ? after[7] : after[size == 48 ? 10 : 7];
        fprintf(stderr, "RM fd=%d escape=%#x %s=%#x status=%#x rc=%d errno=%d\n",
                fd, nr, control ? "cmd" : "class", before[index], status, rc, rc < 0 ? saved : 0);
        if (control && before[2] == 0x20801301 && before[6] == 16) {
            uint32_t hdr[4], pairs[256];
            if (sample((void *)(uintptr_t)heap_u64(before, 4), hdr, 4) && hdr[0] && hdr[0] <= 128 &&
                sample((void *)(uintptr_t)heap_u64(hdr, 2), pairs, hdr[0]*2)) {
                fprintf(stderr, "FB_INFO object=%#x", before[1]);
                for (unsigned i = 0; i < hdr[0]; ++i)
                    fprintf(stderr, " %#x=%#x", pairs[2*i], pairs[2*i+1]);
                fputc('\n', stderr);
            }
        }
        if (control && ((before[2] == 0x20801823 && before[6] == 420) ||
                        (before[2] == 0x20800102 && before[6] == 564))) {
            uint32_t d[141];
            if (sample((void *)(uintptr_t)heap_u64(before, 4), d, before[6] / 4) && d[0] <= (before[6] - 4) / 8) {
                fprintf(stderr, "%s object=%#x count=%u", before[2] == 0x20800102 ? "GPU_INFO" : "BUS_INFO", before[1], d[0]);
                for (unsigned i = 0; i < d[0]; ++i)
                    fprintf(stderr, " %#x=%#x", d[1+2*i], d[2+2*i]);
                fputc('\n', stderr);
            }
        }
        if (alloc && before[3] == 0x80) {
            uint32_t d[14];
            uintptr_t ptr = before[4] | ((uint64_t)before[5] << 32);
            if (sample((void *)ptr, d, 14))
                fprintf(stderr, "RM DEVICE handle=%#x flags=%#x size=%#llx start=%#llx limit=%#llx mode=%u\n",
                        after[2], d[4], heap_u64(d, 6), heap_u64(d, 8), heap_u64(d, 10), d[12]);
        }
        if (control && !rc && !status && before[6] == 16 &&
            (before[2] == 0x801701 || before[2] == 0x801102 || before[2] == 0x801301)) {
            uint32_t d[4];
            unsigned char caps[64];
            if (sample((void *)(uintptr_t)heap_u64(before, 4), d, 4) && d[0] && d[0] <= sizeof(caps)) {
                struct iovec local = {caps, d[0]}, remote = {(void *)(uintptr_t)heap_u64(d, 2), d[0]};
                if (process_vm_readv(getpid(), &local, 1, &remote, 1, 0) == (ssize_t)d[0]) {
                    fprintf(stderr, "RM cap-table cmd=%#x object=%#x bytes=", before[2], before[1]);
                    for (unsigned i = 0; i < d[0]; ++i) fprintf(stderr, "%02x", caps[i]);
                    fputc('\n', stderr);
                }
            }
        }
        if (control && before[2] == 0x801806 && before[6] == 192) {
            uint32_t d[48];
            uintptr_t ptr = before[4] | ((uint64_t)before[5] << 32);
            if (sample((void *)ptr, d, 48))
                fprintf(stderr, "RM VA_CAPS device=%#x space=%#x bits=%u big=%u base=%#llx mask=%#llx\n",
                        before[1], d[41], d[0], d[3], heap_u64(d, 42), heap_u64(d, 46));
        }
        if (control && before[2] == 0x13a && !rc && !status)
            trace_matrix(before);
        if (control && !rc && !status && (before[2] == 0x20808162 ||
                                            before[2] == 0x20803002 ||
                                            before[2] == 0x20801701 ||
                                            before[2] == 0x20800110)) {
            uint64_t params = before[4] | ((uint64_t)before[5] << 32);
            uint32_t data[4] = {0};
            size_t words = before[6] < 16 ? before[6] / 4 : 4;
            unsigned char byte = 0;
            struct iovec local = {&byte, 1}, remote = {(void *)(uintptr_t)params, 1};
            if (before[6] == 1 && process_vm_readv(getpid(), &local, 1, &remote, 1, 0) == 1)
                fprintf(stderr, "RM reply cmd=%#x object=%#x byte=%#x\n",
                        before[2], before[1], byte);
            else if (words && sample((void *)(uintptr_t)params, data, words))
                fprintf(stderr, "RM reply cmd=%#x object=%#x size=%u first=%#x,%#x,%#x,%#x\n",
                        before[2], before[1], before[6], data[0], data[1], data[2], data[3]);
        }

        if (control && before[2] == 0x20808162 && before[6] == 1 && !rc && !status) {
            uint64_t params = before[4] | ((uint64_t)before[5] << 32);
            unsigned char value;
            struct iovec local = {&value, 1}, remote = {(void *)(uintptr_t)params, 1};
            if (process_vm_readv(getpid(), &local, 1, &remote, 1, 0) == 1)
                fprintf(stderr, "RM params cmd=%#x value=%#x\n", before[2], value);
        }
        if (control && (before[2] == 0x215 || before[2] == 0x216 ||
                        before[2] == 0x127 || before[2] == 0x12b)) {
            uint64_t params = before[4] | ((uint64_t)before[5] << 32);
            uint32_t data[35];
            int peer = before[2] == 0x127 || before[2] == 0x12b;
            size_t words = peer ? 34 : 2;
            if (before[6] >= words * sizeof(*data) &&
                sample((void *)(uintptr_t)params, data, words)) {
                fprintf(stderr, "RM params cmd=%#x gpu0=%#x gpu1=%#x",
                        before[2], data[0], data[1]);
                if (peer)
                    fprintf(stderr, " gpuCount=%u caps=%#x", data[32], data[33]);
                fputc('\n', stderr);
            }
        }
    } else if (heap && sample((void *)argument, heap_after, 46)) {
        fprintf(stderr, "RM fd=%d escape=0x4a heap_func=%u status=%#x rc=%d errno=%d\n",
                fd, heap_before[2], heap_after[5], rc, rc < 0 ? saved : 0);
        trace_heap_alloc(heap_before, heap_after);
    } else if (rm) {
        fprintf(stderr, "RM fd=%d escape=%#x size=%u rc=%d errno=%d\n",
                fd, nr, size, rc, rc < 0 ? saved : 0);
    }
    if (!rm) trace_uvm(fd, request, argument, rc);
    errno = saved;
    return rc;
}
