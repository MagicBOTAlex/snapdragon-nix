# Optional: publish real CDSP/NPU utilization to /run/npu-load for btop and
# other consumers (T8). Not imported by aspire14.nix yet — add
#   ./npu-load.nix
# to its `imports` (or to a test variant) when the metric is wanted on every
# boot; nothing else depends on it and btop falls back to state + clients when
# the file is absent or stale.
#
# The helper is a signed-PD FastRPC client of the DSP-side sysmon service, so
# it must run as root for two reasons: /run is root-writable, and (unlike the
# Gemma backend) the sysmon query service rejects unsigned PDs with
# AEE_EBADPERMS (0x4e).
{ pkgs, ... }:
let
  base = pkgs.callPackage ../pkgs/fastrpc.nix { };
  npu-profile = pkgs.callPackage ../pkgs/npu-profile { fastrpc = base; };
in
{
  systemd.services.npu-load = {
    description = "Publish CDSP/NPU utilization to /run/npu-load (npu-profile)";
    wantedBy = [ "multi-user.target" ];
    after = [ "dev-fastrpc\\x2dcdsp.device" ];
    wants = [ "dev-fastrpc\\x2dcdsp.device" ];
    environment.ADSP_LIBRARY_PATH = "/etc/qcom/dsp/cdsp";
    serviceConfig = {
      Type = "simple";
      # -q: no per-sample stdout line; one journal entry per second kept
      # journald dirtying its files around the clock.
      ExecStart = "${npu-profile}/bin/npu-profile -i 1000 -l -q -w /run/npu-load";
      Restart = "on-failure";
      RestartSec = 5;
      # A crashed CDSP must not turn this into a restart loop.
      StartLimitBurst = 5;
      StartLimitIntervalSec = 300;
    };
  };
}
