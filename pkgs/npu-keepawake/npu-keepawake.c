// SPDX-License-Identifier: MIT
//
// npu-keepawake: hold a CDSP sleep-latency vote so the CDSP doesn't enter deep
// power collapse. See notes/el2-npu-2.md.
//
// There is no Hexagon SDK here, so no custom DSP code. Instead this reuses the
// DSP-side benchmark skel that ships with Acer's CDSP package
// (libbenchmark_skel.so, Hexagon SDK "benchmark" example, same CDSP build as
// the firmware). Its method 2 is
//   benchmark_setClocks(int32 powerLevel, int32 latency, int32 dcvsEnable)
// (one 12-byte input buffer, sc 0x02010000). What it does:
//   1. HAP_power_set(apptype = COMPUTE_CLIENT)
//   2. HAP_power_set(DCVS_v2: dcvs_enable=1, option=POWER_SAVER, set_latency=1,
//      latency=<latency>, set_dcvs_params=1,
//      target_corner=table[min(powerLevel,7)], min=max=DISABLE)
//      table = {MAX, TURBO, NOM_PLUS, NOM, SVS_PLUS, SVS, SVS2, DISABLE}
//   3. HAP_power_set(HVX power_up=1)
// dcvsEnable is ignored by that skel. powerLevel 7 => no clock-corner floor, so
// the only real effect is the sleep-latency vote (+ HVX kept powered).
// The vote belongs to this process's unsigned user PD on the CDSP and goes
// away when the PD is torn down (process exit or handle close).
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

#define SKEL_URI "file:///libbenchmark_skel.so?benchmark_skel_handle_invoke&_modver=1.0" CDSP_DOMAIN
#define METHOD_SET_CLOCKS 2

static volatile sig_atomic_t stop;

static void on_signal(int sig) { (void)sig; stop = 1; }

static int set_clocks(remote_handle64 h, int32_t level, int32_t latency) {
  int32_t in[3] = {level, latency, 1};
  remote_arg arg;

  arg.buf.pv = in;
  arg.buf.nLen = sizeof(in);
  return remote_handle64_invoke(h, REMOTE_SCALARS_MAKE(METHOD_SET_CLOCKS, 1, 0), &arg);
}

static void usage(const char *p) {
  fprintf(stderr,
          "usage: %s [-l latency_us] [-p power_level] [-i interval_s] [-t hold_s]\n"
          "  -l  CDSP sleep-latency vote in microseconds (default 10; the DSP\n"
          "      then avoids low-power modes with a longer wakeup latency)\n"
          "  -p  benchmark power level 0..7 (default 7 = no clock floor;\n"
          "      0 = MAX corner, don't)\n"
          "  -i  re-assert the vote every N s, exit 1 if the CDSP stops\n"
          "      answering (default 60, 0 = never)\n"
          "  -t  exit after N s (default 0 = run until SIGTERM/SIGINT)\n",
          p);
}

int main(int argc, char **argv) {
  long latency = 10, level = 7, interval = 60, hold = 0;
  struct remote_rpc_control_unsigned_module um = {CDSP_DOMAIN_ID, 1};
  remote_handle64 h = 0;
  time_t start, last;
  int c, err;

  while ((c = getopt(argc, argv, "l:p:i:t:h")) != -1) {
    switch (c) {
    case 'l': latency = strtol(optarg, NULL, 0); break;
    case 'p': level = strtol(optarg, NULL, 0); break;
    case 'i': interval = strtol(optarg, NULL, 0); break;
    case 't': hold = strtol(optarg, NULL, 0); break;
    default: usage(argv[0]); return 2;
    }
  }
  if (latency < 10 || latency > 65535 || level < 0 || level > 7 || interval < 0 || hold < 0) {
    usage(argv[0]);
    return 2;
  }

  setvbuf(stdout, NULL, _IOLBF, 0);
  signal(SIGTERM, on_signal);
  signal(SIGINT, on_signal);

  err = remote_session_control(DSPRPC_CONTROL_UNSIGNED_MODULE, &um, sizeof(um));
  if (err) {
    fprintf(stderr, "npu-keepawake: unsigned PD request failed: 0x%x\n", err);
    return 1;
  }
  err = remote_handle64_open(SKEL_URI, &h);
  if (err) {
    fprintf(stderr, "npu-keepawake: open %s failed: 0x%x\n", SKEL_URI, err);
    return 1;
  }
  err = set_clocks(h, (int32_t)level, (int32_t)latency);
  if (err) {
    fprintf(stderr, "npu-keepawake: setClocks failed: 0x%x\n", err);
    remote_handle64_close(h);
    return 1;
  }
  printf("npu-keepawake: CDSP sleep-latency vote %ld us held (power level %ld)\n", latency, level);

  start = last = time(NULL);
  while (!stop) {
    time_t now;

    sleep(1);
    now = time(NULL);
    if (hold && now - start >= hold)
      break;
    if (interval && now - last >= interval) {
      last = now;
      err = set_clocks(h, (int32_t)level, (int32_t)latency);
      if (err) {
        fprintf(stderr, "npu-keepawake: CDSP stopped answering: 0x%x\n", err);
        return 1;
      }
    }
  }

  remote_handle64_close(h);
  printf("npu-keepawake: vote released\n");
  return 0;
}
