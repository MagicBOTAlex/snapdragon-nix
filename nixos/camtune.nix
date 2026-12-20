# libcamera SoftISP tuning for the OV05C10 front webcam (notes/camtune.md).
#
# The simple-pipeline IPA looks for <IPA config path>/simple/<sensor>.yaml and
# otherwise falls back to uncalibrated.yaml. nixpkgs' libcamera has its
# sysconfdir in the store (…-libcamera-0.7.2/etc/libcamera/ipa), so a plain
# /etc/libcamera/ipa/simple/ov05c10.yaml is NOT searched. Patching libcamera
# would rebuild PipeWire and friends, so point LIBCAMERA_IPA_CONFIG_PATH at
# /etc/libcamera/ipa instead. That path is searched first, then the store
# defaults, so other sensors still get uncalibrated.yaml.
# (LIBCAMERA_SIMPLE_TUNING_FILE would force this one file on every
# simple-pipeline camera; not used.)
{ ... }:
let
  ipaConfigPath = "/etc/libcamera/ipa";
in
{
  environment.etc."libcamera/ipa/simple/ov05c10.yaml".source = ../camera/ov05c10.yaml;

  # Login shells (cam, qcam, apps started from a session) ...
  environment.sessionVariables.LIBCAMERA_IPA_CONFIG_PATH = ipaConfigPath;
  # ... and the PipeWire/WirePlumber user services that host the libcamera
  # SPA plugin (the path apps like browsers and Plasma use).
  systemd.user.services.pipewire.environment.LIBCAMERA_IPA_CONFIG_PATH = ipaConfigPath;
  systemd.user.services.wireplumber.environment.LIBCAMERA_IPA_CONFIG_PATH = ipaConfigPath;
}
