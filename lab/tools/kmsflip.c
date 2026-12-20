// kmsflip: keep a CRTC active with continuous page flips and print the
// achieved flip rate. Page flips complete on vblank, so the rate equals the
// panel refresh — which makes it a compositor-style VRR probe.
//   kmsflip [seconds] [card]
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sys/select.h>
#include <sys/mman.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

static int fd;
static volatile unsigned long flips;

static void flip_handler(int fd_, unsigned int seq, unsigned int tv_sec,
                         unsigned int tv_usec, void *data)
{
    (void)fd_; (void)seq; (void)tv_sec; (void)tv_usec; (void)data;
    flips++;
}

int main(int argc, char **argv) {
    int secs = argc > 1 ? atoi(argv[1]) : 6;
    const char *dev = argc > 2 ? argv[2] : "/dev/dri/card1";
    fd = open(dev, O_RDWR);
    if (fd < 0) { perror("open"); return 1; }

    drmModeRes *res = drmModeGetResources(fd);
    if (!res) { perror("resources"); return 1; }

    unsigned int crtc = 0, conn_id = 0;
    drmModeModeInfo mode;
    memset(&mode, 0, sizeof(mode));
    for (int i = 0; i < res->count_connectors && !crtc; i++) {
        drmModeConnector *c = drmModeGetConnector(fd, res->connectors[i]);
        if (!c) continue;
        if (c->connection == DRM_MODE_CONNECTED && c->count_modes > 0 &&
            c->connector_type == DRM_MODE_CONNECTOR_eDP && c->encoder_id) {
            drmModeEncoder *e = drmModeGetEncoder(fd, c->encoder_id);
            if (e) { crtc = e->crtc_id; drmModeFreeEncoder(e); }
            conn_id = c->connector_id;
            /* prefer the highest refresh mode */
            mode = c->modes[0];
            for (int m = 1; m < c->count_modes; m++)
                if (c->modes[m].vrefresh > mode.vrefresh) mode = c->modes[m];
        }
        drmModeFreeConnector(c);
    }
    if (!crtc) { fprintf(stderr, "no active eDP CRTC\n"); return 1; }

    struct drm_mode_create_dumb cd = {0};
    cd.width = mode.hdisplay; cd.height = mode.vdisplay; cd.bpp = 32;
    if (drmIoctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd)) { perror("create dumb"); return 1; }

    unsigned int fb = 0;
    if (drmModeAddFB(fd, cd.width, cd.height, 24, 32, cd.pitch, cd.handle, &fb)) {
        perror("addfb"); return 1;
    }
    struct drm_mode_map_dumb md = { .handle = cd.handle };
    if (drmIoctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &md)) { perror("map dumb"); return 1; }
    void *map = mmap(0, cd.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, md.offset);
    if (map == MAP_FAILED) { perror("mmap"); return 1; }
    memset(map, 0x40, cd.size);

    if (drmModeSetCrtc(fd, crtc, fb, 0, 0, &conn_id, 1, &mode)) { perror("setcrtc"); return 1; }

    drmEventContext ev = { .version = 2, .page_flip_handler = flip_handler };
    unsigned long last = 0;
    for (int s = 0; s < secs; s++) {
        double t0 = (double)clock() / CLOCKS_PER_SEC;
        (void)t0;
        time_t end = time(NULL) + 1;
        while (time(NULL) < end) {
            if (drmModePageFlip(fd, crtc, fb, DRM_MODE_PAGE_FLIP_EVENT, NULL)) {
                perror("pageflip");
                break;
            }
            fd_set fds;
            FD_ZERO(&fds); FD_SET(fd, &fds);
            struct timeval tv = { .tv_sec = 1, .tv_usec = 0 };
            if (select(fd + 1, &fds, NULL, NULL, &tv) > 0)
                drmHandleEvent(fd, &ev);
        }
        printf("flips/s = %lu (mode %dx%d@%d)\n", flips - last,
               mode.hdisplay, mode.vdisplay, mode.vrefresh);
        fflush(stdout);
        last = flips;
    }
    drmModeRmFB(fd, fb);
    close(fd);
    return 0;
}
