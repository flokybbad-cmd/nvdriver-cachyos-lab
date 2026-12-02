#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

int main(int argc, char **argv) {
    if (argc != 2) return 2;
    int fd = open(argv[1], O_RDWR);
    if (fd < 0) { perror(argv[1]); return 1; }
    if (drmSetClientCap(fd, DRM_CLIENT_CAP_ATOMIC, 1)) { perror("atomic KMS"); return 1; }
    drmModeRes *res = drmModeGetResources(fd);
    drmModePlaneRes *planes = drmModeGetPlaneResources(fd);
    if (!res || !planes) { perror("DRM resources"); return 1; }
    printf("atomic KMS: connectors=%d CRTCs=%d planes=%u\n",
           res->count_connectors, res->count_crtcs, planes->count_planes);
    int ok = res->count_connectors && res->count_crtcs && planes->count_planes;
    drmModeFreeResources(res);
    drmModeFreePlaneResources(planes);
    close(fd);
    return ok ? 0 : 1;
}
