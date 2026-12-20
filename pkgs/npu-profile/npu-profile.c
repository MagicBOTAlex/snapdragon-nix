// SPDX-License-Identifier: BSD-3-Clause
//
// npu-profile: real CDSP/NPU utilization on the Snapdragon X (x1p42100).
//
// The kernel has no counter for the Hexagon NPU: fastrpc.ko has no fdinfo, the
// CDSP has no devfreq and qcom_stats only reports RPMh sleep. The load numbers
// live on the DSP side and are published by the sysmon service ("/dev/sysmonquery"
// inside the CDSP image). The CDSP firmware set includes the matching guest-PD
// client skel, libsysmonquery_skel.so, so this is a plain FastRPC user PD call:
//
//   remote_handle64_open("file:///libsysmonquery_skel.so?sysmonquery_skel_handle_invoke"
//                        "&_modver=1.0&_dom=cdsp")
//   method 2  sysmonquery_init(handle, npu_flag)
//   method 3  sysmonquery_get_profdata(handle, profdata, len, &n_metrics, npu_flag)
//   method 4  sysmonquery_deinit(handle, npu_flag)
//
// ABI (method IDs 0=open, 1=close, 2=init, 3=get_profdata, 4=deinit;
// scalars MAKE(3,1,2)) as in Qualcomm's open-source libqcperf (backends/qcom-dsp, dspquery_stub.c).
// struct sysmon_query_prof_data is 60 bytes:
//   float q6_utilization;  // % of max Q6 clock
//   u32   q6_clock;        // kHz
//   float reserved0;
//   float hvx_utilization; // %
//   float hmx_utilization; // %
//   float reserved1..9;
//
// The output buffer must be rpcmem (ION/DMA) memory: the DSP writes into it.
#include <errno.h>
#include <getopt.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <fastrpc/remote.h>
#include <fastrpc/rpcmem.h>

#define SKEL_URI "file:///libsysmonquery_skel.so?sysmonquery_skel_handle_invoke&_modver=1.0" CDSP_DOMAIN

#define METHOD_INIT 2
#define METHOD_GET_PROFDATA 3
#define METHOD_DEINIT 4

#define PROFDATA_LEN 60

struct sysmon_profdata {
  float q6_utilization;  // % of max Q6 clock (effective clock / max clock)
  uint32_t q6_clock_khz;
  float reserved0;
  float hvx_utilization;  // % of max Q6 clock
  float hmx_utilization;  // % of max Q6 clock
  float reserved[10];
};
_Static_assert(sizeof(struct sysmon_profdata) == PROFDATA_LEN, "profdata ABI is 60 bytes");

static volatile sig_atomic_t stop;

static void on_signal(int sig) { (void)sig; stop = 1; }

static int invoke_init(remote_handle64 h, uint32_t npu_flag) {
  uint32_t in[1] = {npu_flag};
  remote_arg arg = {.buf = {.pv = in, .nLen = sizeof(in)}};

  return remote_handle64_invoke(h, REMOTE_SCALARS_MAKE(METHOD_INIT, 1, 0), &arg);
}

static int invoke_deinit(remote_handle64 h, uint32_t npu_flag) {
  uint32_t in[1] = {npu_flag};
  remote_arg arg = {.buf = {.pv = in, .nLen = sizeof(in)}};

  return remote_handle64_invoke(h, REMOTE_SCALARS_MAKE(METHOD_DEINIT, 1, 0), &arg);
}

static int invoke_get_profdata(remote_handle64 h, void *buf, uint32_t len, int *n_metrics, uint32_t npu_flag) {
  uint32_t in[2] = {len, npu_flag};
  remote_arg args[3];

  args[0].buf.pv = in;
  args[0].buf.nLen = sizeof(in);
  args[1].buf.pv = n_metrics;
  args[1].buf.nLen = sizeof(*n_metrics);
  args[2].buf.pv = buf;
  args[2].buf.nLen = len;
  return remote_handle64_invoke(h, REMOTE_SCALARS_MAKE(METHOD_GET_PROFDATA, 1, 2), args);
}

static void hexdump(const void *p, size_t n) {
  const unsigned char *b = p;

  for (size_t i = 0; i < n; i += 16) {
    fprintf(stderr, "%04zx:", i);
    for (size_t j = 0; j < 16 && i + j < n; j++)
      fprintf(stderr, " %02x", b[i + j]);
    fputc('\n', stderr);
  }
}

static int write_load_file(const char *path, const struct sysmon_profdata *d, int n_metrics) {
  char tmp[256];
  FILE *f;

  if (snprintf(tmp, sizeof(tmp), "%s.tmp", path) >= (int)sizeof(tmp))
    return -1;
  f = fopen(tmp, "w");
  if (!f)
    return -1;
  fprintf(f,
          "ts=%lld\n"
          "q6=%.2f\n"
          "clock_khz=%u\n"
          "hvx=%.2f\n"
          "hmx=%.2f\n"
          "metrics=%d\n",
          (long long)time(NULL), d->q6_utilization, d->q6_clock_khz, d->hvx_utilization, d->hmx_utilization,
          n_metrics);
  if (fclose(f) != 0)
    return -1;
  return rename(tmp, path);
}

static void usage(const char *p) {
  fprintf(stderr,
          "usage: %s [-i ms] [-n count] [-l] [-w path] [-u] [-r] [-L len] [-q]\n"
          "  -i  sample interval in ms (default 1000)\n"
          "  -n  number of samples (default 1, 0 = until SIGINT/SIGTERM)\n"
          "  -l  loop forever (same as -n 0)\n"
          "  -w  also write the latest sample to this file (loop mode default: /run/npu-load)\n"
          "  -u  request an unsigned PD (default: signed PD, like libqcperf)\n"
          "  -r  hexdump the raw profdata buffer to stderr on every sample\n"
          "  -L  profdata buffer length to pass (default %d; try 256 to see extra fields)\n"
          "  -q  quiet: no per-sample line, only the -w file\n",
          p, PROFDATA_LEN);
}

int main(int argc, char **argv) {
  long interval_ms = 1000, count = 1, len = PROFDATA_LEN;
  const char *load_path = NULL;
  int flag_unsigned = 0, flag_raw = 0, flag_quiet = 0;
  struct remote_rpc_control_unsigned_module um = {CDSP_DOMAIN_ID, 1};
  struct sysmon_profdata *prof;
  remote_handle64 h = 0;
  int c, err, n_metrics = 0;

  while ((c = getopt(argc, argv, "i:n:lw:urL:qh")) != -1) {
    switch (c) {
    case 'i': interval_ms = strtol(optarg, NULL, 0); break;
    case 'n': count = strtol(optarg, NULL, 0); break;
    case 'l': count = 0; break;
    case 'w': load_path = optarg; break;
    case 'u': flag_unsigned = 1; break;
    case 'r': flag_raw = 1; break;
    case 'L': len = strtol(optarg, NULL, 0); break;
    case 'q': flag_quiet = 1; break;
    default: usage(argv[0]); return 2;
    }
  }
  if (interval_ms < 1 || count < 0 || len < PROFDATA_LEN || len > 65536) {
    usage(argv[0]);
    return 2;
  }
  if (!load_path && count == 0)
    load_path = "/run/npu-load";

  setvbuf(stdout, NULL, _IOLBF, 0);
  signal(SIGTERM, on_signal);
  signal(SIGINT, on_signal);

  if (flag_unsigned) {
    err = remote_session_control(DSPRPC_CONTROL_UNSIGNED_MODULE, &um, sizeof(um));
    if (err) {
      fprintf(stderr, "npu-profile: unsigned PD request failed: 0x%x\n", err);
      return 1;
    }
  }

  err = remote_handle64_open(SKEL_URI, &h);
  if (err) {
    fprintf(stderr, "npu-profile: open %s failed: 0x%x\n", SKEL_URI, err);
    return 1;
  }

  err = invoke_init(h, 0);
  if (err) {
    fprintf(stderr, "npu-profile: sysmonquery_init failed: 0x%x\n", err);
    remote_handle64_close(h);
    return 1;
  }

  prof = rpcmem_alloc(RPCMEM_HEAP_ID_SYSTEM, RPCMEM_DEFAULT_FLAGS, (int)len);
  if (!prof) {
    fprintf(stderr, "npu-profile: rpcmem_alloc(%ld) failed\n", len);
    invoke_deinit(h, 0);
    remote_handle64_close(h);
    return 1;
  }
  memset(prof, 0, (size_t)len);

  // The DSP reports the average since the previous query. The first query of a
  // fresh session has no reference point: it comes back with q6_clock = 0 and
  // q6_utilization == hvx_utilization (the whole session's counters). Drop it.
  n_metrics = 0;
  err = invoke_get_profdata(h, prof, (uint32_t)len, &n_metrics, 0);
  if (err) {
    fprintf(stderr, "npu-profile: sysmonquery_get_profdata (warm-up) failed: 0x%x\n", err);
    rpcmem_free(prof);
    invoke_deinit(h, 0);
    remote_handle64_close(h);
    return 1;
  }

  for (long i = 0; !stop && (count == 0 || i < count); i++) {
    // Always wait one interval, including before the first printed sample: the
    // DSP averages since the previous query, so a query issued right after the
    // warm-up would divide by ~0 and come back with the sentinel-ish first value.
    {
      struct timespec ts = {.tv_sec = interval_ms / 1000, .tv_nsec = (interval_ms % 1000) * 1000000L};
      while (nanosleep(&ts, &ts) == -1 && errno == EINTR && !stop) {
      }
      if (stop)
        break;
    }

    n_metrics = 0;
    err = invoke_get_profdata(h, prof, (uint32_t)len, &n_metrics, 0);
    if (err) {
      fprintf(stderr, "npu-profile: sysmonquery_get_profdata failed: 0x%x (CDSP gone?)\n", err);
      rpcmem_free(prof);
      invoke_deinit(h, 0);
      remote_handle64_close(h);
      return 1;
    }
    if (flag_raw)
      hexdump(prof, (size_t)len);

    if (!flag_quiet) {
      printf("npu q6=%.1f%% clock=%.0fMHz hvx=%.1f%% hmx=%.1f%% metrics=%d\n", prof->q6_utilization,
             prof->q6_clock_khz / 1000.0, prof->hvx_utilization, prof->hmx_utilization, n_metrics);
    }
    if (load_path && write_load_file(load_path, prof, n_metrics))
      fprintf(stderr, "npu-profile: cannot write %s: %s\n", load_path, strerror(errno));
  }

  rpcmem_free(prof);
  err = invoke_deinit(h, 0);
  if (err)
    fprintf(stderr, "npu-profile: sysmonquery_deinit failed: 0x%x\n", err);
  remote_handle64_close(h);
  return 0;
}
