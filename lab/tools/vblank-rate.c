// vblank-rate: measure the real refresh rate of the active CRTC.
// Waits for 200 vblanks and prints the measured rate. No DRM master needed.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <stdint.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

int main(int argc, char **argv) {
    const char *dev = argc > 1 ? argv[1] : "/dev/dri/card1";
    int frames = argc > 2 ? atoi(argv[2]) : 200;
    int fd = open(dev, O_RDWR);
    if (fd < 0) { perror("open"); return 1; }

    drmModeRes *res = drmModeGetResources(fd);
    if (!res) { perror("resources"); return 1; }

    unsigned int crtc = argc > 2 ? (unsigned int)strtoul(argv[2], NULL, 10) : 0;
    for (int i = 0; i < res->count_connectors && !crtc; i++) {
        drmModeConnector *c = drmModeGetConnector(fd, res->connectors[i]);
        if (!c) continue;
        if (c->connection == DRM_MODE_CONNECTED && c->encoder_id) {
            drmModeEncoder *e = drmModeGetEncoder(fd, c->encoder_id);
            if (e) { crtc = e->crtc_id; drmModeFreeEncoder(e); }
        }
        drmModeFreeConnector(c);
    }
    if (!crtc) { fprintf(stderr, "no active CRTC\n"); return 1; }

    int idx = -1;
    for (int i = 0; i < res->count_crtcs; i++)
        if (res->crtcs[i] == crtc) { idx = i; break; }
    if (idx < 0) { fprintf(stderr, "crtc %u not found\n", crtc); return 1; }

    unsigned int type = DRM_VBLANK_RELATIVE;
    if (idx < 4) {
        type |= idx;
    } else {
        type |= DRM_VBLANK_HIGH_CRTC_MASK;
        type |= (idx << DRM_VBLANK_HIGH_CRTC_SHIFT);
    }

    /* one warm-up wait, then time N frames */
    drmVBlank wait = { 0 };
    wait.request.type = type;
    wait.request.sequence = 1;
    if (drmWaitVBlank(fd, &wait)) { perror("drmWaitVBlank(warmup)"); return 1; }

    double t0 = now();
    for (int i = 0; i < frames; i++) {
        drmVBlank w = { 0 };
        w.request.type = type;
        w.request.sequence = 1;
        if (drmWaitVBlank(fd, &w)) { perror("drmWaitVBlank"); return 1; }
    }
    double dt = now() - t0;
    printf("crtc %u (index %d): %d vblanks in %.3f s => %.2f Hz\n",
           crtc, idx, frames, dt, frames / dt);
    drmModeFreeResources(res);
    close(fd);
    return 0;
}
