// SPDX-License-Identifier: MIT
//
// npu-keepawake: keep the CDSP out of deep power collapse at EL2.
//
// The CDSP LPR solver power-collapses as soon as its idle window reaches
// ~23 ms and can fatal in sleep_statsi.c:537 on a late wake.  Any runnable DSP
// thread postpones that decision, so this pings the DSP every N ms.
//
// It must NOT hold a FastRPC user PD: a held PD consumes QuRT ASID/page-table
// resources and later FastRPC sessions fail to spawn (0x8000054f =
// AEE_EQURTBADASID).  Instead this uses the static DSP *utilities* handle 2
// (allowed for users; only handle 1 is rejected) with method 0
// (fastrpc_dsp_utilities_get_dsp_info) - a read-only capability dump with no
// HAP/HVX/DCVS vote and no user PD.  Verified on EL1: 2000 pings + three
// concurrent fastrpc_test sessions all pass.
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/ioctl.h>

#define FASTRPC_IOCTL_INVOKE		_IOWR('R', 3, struct fastrpc_invoke)
#define FASTRPC_IOCTL_INIT_ATTACH	_IO('R', 4)

struct fastrpc_invoke_args {
	uint64_t ptr;
	uint64_t length;
	int32_t  fd;
	uint32_t attr;
};

struct fastrpc_invoke {
	uint32_t handle;
	uint32_t sc;
	uint64_t args;
};

/* REMOTE_SCALARS_MAKE(handle, in, out) */
#define SCALARS_MAKE(h, in, out) \
	(((uint32_t)(h) << 24) | ((uint32_t)(in) << 16) | ((uint32_t)(out) << 8))

#define DSP_UTILITIES_HANDLE	2
#define GET_DSP_INFO_METHOD	0
#define DSP_INFO_WORDS		133

static volatile sig_atomic_t stop;

static void on_signal(int sig) { (void)sig; stop = 1; }

static void usage(const char *p)
{
	fprintf(stderr,
		"usage: %s [-b ping_ms] [-t hold_s]\n"
		"  -b  ping the CDSP every N ms to keep it out of deep sleep\n"
		"      (default 16; must stay below ~23 ms)\n"
		"  -t  exit after N s (default 0 = run until SIGTERM/SIGINT)\n"
		"  -l/-p/-i accepted for compatibility and ignored\n",
		p);
}

int main(int argc, char **argv)
{
	long busy_ms = 16, hold = 0;
	const char *dev = "/dev/fastrpc-cdsp";
	int c, fd = -1, err = 0;
	struct timespec ts;

	while ((c = getopt(argc, argv, "b:l:p:i:t:h")) != -1) {
		switch (c) {
		case 'b': busy_ms = strtol(optarg, NULL, 0); break;
		case 'l': case 'p': case 'i': break;   /* legacy, ignored */
		case 't': hold = strtol(optarg, NULL, 0); break;
		default: usage(argv[0]); return 2;
		}
	}
	if (busy_ms <= 0 || busy_ms >= 1000 || hold < 0) {
		usage(argv[0]);
		return 2;
	}

	setvbuf(stdout, NULL, _IOLBF, 0);
	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);

	/*
	 * This unit starts with DefaultDependencies=no, before sysinit.target,
	 * so the process is already running while the CDSP is still probing.
	 * Poll for the fastrpc device every 5 ms and touch the DSP on the first
	 * open that can succeed: the LPR solver enters deep collapse ~23 ms
	 * after the DSP goes idle, and a late wake is what trips
	 * sleep_statsi.c:537.
	 */
	for (int i = 0; i < 3000; i++) {
		if (access(dev, F_OK) == 0) {
			fd = open(dev, O_RDWR | O_CLOEXEC);
			if (fd >= 0) {
				if (ioctl(fd, FASTRPC_IOCTL_INIT_ATTACH) < 0 &&
				    errno != EALREADY) {
					err = errno;
					close(fd);
					fd = -1;
				} else {
					break;
				}
			}
		}
		if (i == 0 || (i % 200) == 199)
			fprintf(stderr, "npu-keepawake: waiting for CDSP (fd=%d err=%d)\n",
				fd, err);
		usleep(5 * 1000);
	}
	if (fd < 0) {
		fprintf(stderr, "npu-keepawake: CDSP never answered (%d)\n", err);
		return 1;
	}

	clock_gettime(CLOCK_MONOTONIC, &ts);
	printf("npu-keepawake: first ping at %ld.%03ld s after boot, every %ld ms (no user PD)\n",
	       (long)ts.tv_sec, ts.tv_nsec / 1000000L, busy_ms);

	time_t start = time(NULL);
	while (!stop) {
		struct fastrpc_invoke_args args[2];
		struct fastrpc_invoke inv;
		uint32_t in_len = DSP_INFO_WORDS;
		uint32_t out[DSP_INFO_WORDS] = {0};

		args[0].ptr = (uint64_t)(uintptr_t)&in_len;
		args[0].length = sizeof(in_len);
		args[0].fd = -1;
		args[0].attr = 0;
		args[1].ptr = (uint64_t)(uintptr_t)out;
		args[1].length = sizeof(out);
		args[1].fd = -1;
		args[1].attr = 0;

		inv.handle = DSP_UTILITIES_HANDLE;
		inv.sc = SCALARS_MAKE(GET_DSP_INFO_METHOD, 1, 1);
		inv.args = (uint64_t)(uintptr_t)args;

		if (ioctl(fd, FASTRPC_IOCTL_INVOKE, &inv) < 0) {
			fprintf(stderr, "npu-keepawake: invoke: %s\n", strerror(errno));
			close(fd);
			return 1;
		}

		if (hold && time(NULL) - start >= hold)
			break;

		/* sleep, but stay responsive to signals */
		ts.tv_sec = busy_ms / 1000;
		ts.tv_nsec = (busy_ms % 1000) * 1000000L;
		nanosleep(&ts, NULL);
	}

	close(fd);
	printf("npu-keepawake: stopped\n");
	return 0;
}
