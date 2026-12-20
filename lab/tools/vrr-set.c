// vrr-set: set the CRTC VRR_ENABLED property (needs DRM master).
//   vrr-set [0|1] [card]      prints the property and value it wrote
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>
#include <xf86drm.h>
#include <xf86drmMode.h>

int main(int argc, char **argv) {
    unsigned long long v = argc > 1 ? strtoull(argv[1], NULL, 0) : 1;
    const char *dev = argc > 2 ? argv[2] : "/dev/dri/card1";
    int fd = open(dev, O_RDWR);
    if (fd < 0) { perror("open"); return 1; }

    drmModeRes *res = drmModeGetResources(fd);
    if (!res) { perror("resources"); return 1; }

    unsigned int crtc = 0;
    for (int i = 0; i < res->count_connectors && !crtc; i++) {
        drmModeConnector *c = drmModeGetConnector(fd, res->connectors[i]);
        if (!c) continue;
        if (c->connection == DRM_MODE_CONNECTED &&
            c->connector_type == DRM_MODE_CONNECTOR_eDP && c->encoder_id) {
            drmModeEncoder *e = drmModeGetEncoder(fd, c->encoder_id);
            if (e) { crtc = e->crtc_id; drmModeFreeEncoder(e); }
        }
        drmModeFreeConnector(c);
    }
    if (!crtc) { fprintf(stderr, "no active CRTC\n"); return 1; }

    drmModeObjectProperties *props =
        drmModeObjectGetProperties(fd, crtc, DRM_MODE_OBJECT_CRTC);
    if (!props) { perror("props"); return 1; }

    unsigned int prop_id = 0;
    for (unsigned int i = 0; i < props->count_props; i++) {
        drmModePropertyRes *p = drmModeGetProperty(fd, props->props[i]);
        if (!p) continue;
        if (!strcmp(p->name, "VRR_ENABLED")) prop_id = p->prop_id;
        drmModeFreeProperty(p);
    }
    if (!prop_id) { fprintf(stderr, "no VRR_ENABLED on crtc %u\n", crtc); return 1; }

    int rc = drmModeObjectSetProperty(fd, crtc, DRM_MODE_OBJECT_CRTC, prop_id, v);
    printf("crtc %u VRR_ENABLED(%u) = %llu -> %s\n", crtc, prop_id, v,
           rc ? strerror(-rc) : "ok");
    drmModeFreeObjectProperties(props);
    drmModeFreeResources(res);
    close(fd);
    return rc ? 1 : 0;
}
