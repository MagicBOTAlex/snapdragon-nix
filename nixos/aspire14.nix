{ config, pkgs, lib, ... }:
let
  fwDir = "qcom/x1p42100/ACER/A14-11M";
  fwFiles = [
    "qcdxkmsucpurwa.mbn"
    "qcadsp8380.mbn"
    "adsp_dtbs.elf"
    "qccdsp8380.mbn"
    "cdsp_dtbs.elf"
    "qcvss8380_pa.mbn"
  ];
  # Optional proprietary firmware: never part of this repository. Point
  # snapdragon.firmware.path at a local copy of the vendor firmware tree.
  fwPath = config.snapdragon.firmware.path;
  haveBlobs = fwPath != null && builtins.pathExists (fwPath + "/lib");
  acerFirmware = pkgs.runCommand "acer-a14-11m-firmware" { } ''
    mkdir -p $out/lib
    cp -r ${builtins.path { path = fwPath + "/lib"; name = "acer-fw"; }}/firmware $out/lib/
  '';

  # Wi-Fi (WCN7850 "NCM825A", PCI 17cb:1107, subsystem 1a3b:6580, board-id 0xff).
  # The board-2.bin in nixpkgs' linux-firmware (20260916) has no entry for this
  # Acer/AzureWave subsystem ID, so ath12k fails with "failed to fetch board
  # data ... -2". The generic NCM825A board file (1a3b:6580/6581) is the blob
  # board-2.bin already ships for e.g. 14cd:9618 (sha256 d4f92e9f11bc...). We extract that blob and install it as
  # board.bin, which ath12k falls back to after the board-2.bin lookup;
  # amss.bin, m3.bin and the regdb stay linux-firmware's.
  # Upstream added the same mapping (1a3b:6580/6581 -> d4f92e9f11bc) in
  # linux-firmware 13c0f7407dba (2026-11-30, after tag 20261124): drop
  # wlanBoardFix once nixpkgs ships a newer linux-firmware.

  # Copies the data of one board-2.bin entry (ATH12K_BD_IE_BOARD: name and
  # data sub-IEs after the 20-byte magic) to a file.
  extractBoard = pkgs.writeText "extract-board.py" ''
    import sys, struct
    d = open(sys.argv[1], "rb").read()
    want = b"bus=pci,vendor=17cb,device=1107,subsystem-vendor=14cd,subsystem-device=9618,qmi-chip-id=2,qmi-board-id=255"
    o = 20
    while o + 8 <= len(d):
        i, l = struct.unpack_from("<II", d, o)
        b = d[o + 8:o + 8 + l]
        o += 8 + ((l + 3) & ~3)
        p = 0; names = []; data = None
        while p + 8 <= len(b):
            s, sl = struct.unpack_from("<II", b, p)
            v = b[p + 8:p + 8 + sl]
            p += 8 + ((sl + 3) & ~3)
            if s == 0: names.append(v)
            elif s == 1: data = v
        if want in names:
            open(sys.argv[2], "wb").write(data)
            sys.exit(0)
    sys.exit("entry not found")
  '';
  wlanBoardFix = lib.hiPrio (pkgs.runCommand "wcn7850-ncm825-board" { nativeBuildInputs = [ pkgs.python3 pkgs.zstd ]; } ''
    d=$out/lib/firmware/ath12k/WCN7850/hw2.0; mkdir -p $d
    src=${pkgs.linux-firmware}/lib/firmware/ath12k/WCN7850/hw2.0/board-2.bin
    if [ -e $src ]; then cp $src b2.bin; else zstd -dc $src.zst > b2.bin; fi
    python3 ${extractBoard} b2.bin $d/board.bin
    sha256sum $d/board.bin | grep -q ^d4f92e9f11bc || { echo "unexpected board blob"; exit 1; }
  '');
  # Audio. The DT card model "X1E80100-ACER-Aspire-14-AI"
  # makes q6apm request qcom/x1e80100/<model>-tplg.bin; reuse the Romulus
  # topology (2x WSA, WCD, VA DMIC), like the Zenbook A14/T14s/OmniBook.
  # A copy, not a symlink: compressFirmware would turn a link into one
  # pointing at a .zst that doesn't exist in the uncompressed linux-firmware.
  audioTopology = pkgs.runCommand "acer-a14-audio-topology" { } ''
    d=$out/lib/firmware/qcom/x1e80100; mkdir -p $d
    cp ${pkgs.linux-firmware}/lib/firmware/qcom/x1e80100/X1E80100-Romulus-tplg.bin \
      $d/X1E80100-ACER-Aspire-14-AI-tplg.bin
  '';
  # UCM: alsa-ucm-conf 1.2.16.1 has no Acer entry. DMI_info here is
  # "SX1-Aspire 14 AI-Tiguan_SX1" (board_vendor is SX1, not Acer). Patched copy
  # used only via ALSA_CONFIG_UCM2: overriding alsa-ucm-conf globally would
  # rebuild alsa-lib (its share/alsa/ucm2 links to it) and everything above it.
  #
  # The match goes to Acer-specific files: copies of LENOVO-T14s.conf and
  # T14s-HiFi.conf, made by sed with `grep -q` checks, so a changed upstream
  # file fails the build instead of being silently mis-edited. Differences
  # from the T14s (notes/mics.md):
  #  - Mic: three internal mics (DMIC0/1 on the dmic01 PDM pair and DMIC3 on
  #    dmic23; DMIC2 is the unused duplicate). The Acer topology has a
  #    3-channel MultiMedia4 capture: DEC0=DMIC0, DEC1=DMIC1, DEC2=DMIC3.
  #  - Speaker: PA Volume 6 (0 dB, the kernel cap in x1e80100.c) instead of 12,
  #    and no PlaybackMixerElem. PA stays fixed at the cap and the raw sink gets a
  #    software volume that WirePlumber locks at 1.0 (speaker-protect.nix).
  #    Users only control "Speakers (protected)".
  ucmConf = pkgs.runCommand "alsa-ucm-conf-acer-aspire-ai" { } ''
    mkdir -p $out/share/alsa
    cp -r ${pkgs.alsa-ucm-conf}/share/alsa/ucm2 $out/share/alsa/ucm2
    chmod -R u+w $out/share/alsa/ucm2
    q=$out/share/alsa/ucm2/Qualcomm/x1e80100
    f=$q/x1e80100.conf
    grep -q LENOVO-T14s.conf $f

    # Card file: T14s with our HiFi verb.
    grep -q 'File "/Qualcomm/x1e80100/T14s-HiFi.conf"' $q/LENOVO-T14s.conf
    sed 's|/Qualcomm/x1e80100/T14s-HiFi.conf|/Qualcomm/x1e80100/Acer-Aspire-AI-HiFi.conf|' \
      $q/LENOVO-T14s.conf > $q/Acer-Aspire-AI.conf

    # Speaker sequence: PA 0 dB (6) instead of +9 dB (12), which the cap rejects.
    s=$out/share/alsa/ucm2/codecs/wsa884x/two-speakers/SpeakerSeq.conf
    [ "$(grep -c "PA Volume' 12" $s)" = 2 ]
    sed "s/PA Volume' 12/PA Volume' 6/" $s > $q/Acer-Aspire-AI-SpeakerSeq.conf

    # Mic: 3 internal mics on DEC0/1/2: DMIC0, DMIC1, DMIC3.
    cat > $q/Acer-Aspire-AI-MicEnableSeq.conf <<'EOF'
EnableSequence [
	cset "name='VA DEC0 MUX' VA_DMIC"
	cset "name='VA DMIC MUX0' DMIC0"
	cset "name='VA_AIF1_CAP Mixer DEC0' 1"
	cset "name='VA_DEC0 Volume' 100"
	cset "name='VA DEC1 MUX' VA_DMIC"
	cset "name='VA DMIC MUX1' DMIC1"
	cset "name='VA_AIF1_CAP Mixer DEC1' 1"
	cset "name='VA_DEC1 Volume' 100"
	cset "name='VA DEC2 MUX' VA_DMIC"
	cset "name='VA DMIC MUX2' DMIC3"
	cset "name='VA_AIF1_CAP Mixer DEC2' 1"
	cset "name='VA_DEC2 Volume' 100"
]
EOF
    cat > $q/Acer-Aspire-AI-MicDisableSeq.conf <<'EOF'
DisableSequence [
	cset "name='VA DMIC MUX0' ZERO"
	cset "name='VA_DEC0 Volume' 0"
	cset "name='VA_AIF1_CAP Mixer DEC0' 0"
	cset "name='VA DMIC MUX1' ZERO"
	cset "name='VA_DEC1 Volume' 0"
	cset "name='VA_AIF1_CAP Mixer DEC1' 0"
	cset "name='VA DMIC MUX2' ZERO"
	cset "name='VA_DEC2 Volume' 0"
	cset "name='VA_AIF1_CAP Mixer DEC2' 0"
]
EOF

    h=$q/T14s-HiFi.conf
    grep -q 'Include.wsaspk.File "/codecs/wsa884x/two-speakers/SpeakerSeq.conf"' $h
    grep -q 'PlaybackMixerElem "Speakers"' $h
    grep -q 'Include.vadm0e.File "/codecs/qcom-lpass/va-macro/DMIC0EnableSeq.conf"' $h
    grep -q 'Include.vadm1d.File "/codecs/qcom-lpass/va-macro/DMIC1DisableSeq.conf"' $h
    sed -e 's|Include.wsaspk.File "/codecs/wsa884x/two-speakers/SpeakerSeq.conf"|Include.wsaspk.File "/Qualcomm/x1e80100/Acer-Aspire-AI-SpeakerSeq.conf"|' \
        -e '/SectionDevice."Speaker"/,/^}/{/PlaybackMixer "default:/d;/PlaybackMixerElem "Speakers"/d}' \
        -e 's|Include.vadm0e.File "/codecs/qcom-lpass/va-macro/DMIC0EnableSeq.conf"|Include.vadm0e.File "/Qualcomm/x1e80100/Acer-Aspire-AI-MicEnableSeq.conf"|' \
        -e 's|Include.vadm0d.File "/codecs/qcom-lpass/va-macro/DMIC0DisableSeq.conf"|Include.vadm0d.File "/Qualcomm/x1e80100/Acer-Aspire-AI-MicDisableSeq.conf"|' \
        -e '/Include.vadm1[ed].File/d' \
        $h > $q/Acer-Aspire-AI-HiFi.conf
    a=$q/Acer-Aspire-AI-HiFi.conf
    ! grep -q 'PlaybackMixerElem "Speakers"\|DMIC[01]EnableSeq\|DMIC[01]DisableSeq\|two-speakers/SpeakerSeq' $a
    grep -q 'Acer-Aspire-AI-SpeakerSeq.conf' $a
    grep -q 'Acer-Aspire-AI-MicEnableSeq.conf' $a
    grep -q 'PlaybackMixerElem "HP"' $a
    # 3-channel capture for the 3-mic Acer topology.
    sed -i '/SectionDevice\."Mic"/,/^}/ s|CapturePCM "hw:''${CardId},3"|CapturePCM "hw:''${CardId},3"\n\t\tCaptureChannels 3|' $a
    grep -q 'CaptureChannels 3' $a

    cat >> $f <<'EOF'

# 2x WSA Speakers | 3x Microphones (DMIC0/1/3) | 3x DP/HDMI | 1x WCD Headset
If.AcerAspireAI {
	Condition {
		Type RegexMatch
		String "''${var:DMI_info}"
		Regex "SX1-Aspire 1[46] AI-(Tiguan|Venue)_SX1"
	}
	True.Include.acer.File "/Qualcomm/x1e80100/Acer-Aspire-AI.conf"
}
EOF
  '';
  ucmDir = "${ucmConf}/share/alsa/ucm2";
in
{
  # s2idle has no usable wake source on this laptop except WoWLAN: the power
  # key is EC/HID-mediated (not PMIC), the RTC has no alarm, and the lid switch
  # is demoted from wake source because it chatters. Arm magic-packet wake.
  # The PMIC battery/charger wake sources fire on status changes and wake
  # s2idle within seconds (measured: 14 s). They are not useful wake sources.
  systemd.services.batt-no-wake = {
    description = "Disable qcom-battmgr wakeup sources";
    wantedBy = [ "multi-user.target" ];
    after = [ "sysinit.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "batt-no-wake" ''
        for w in /sys/class/wakeup/*; do
          case "$(cat "$w/name" 2>/dev/null)" in
            qcom-battmgr-*) echo disabled > "$w/device/power/wakeup" 2>/dev/null || true ;;
          esac
        done
      '';
    };
  };

  systemd.services.wowlan = {
    description = "Enable Wi-Fi WoWLAN magic-packet wake";
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # Only once the interface is actually associated: arming before that fails.
      ExecStart = pkgs.writeShellScript "wowlan-arm" ''
        for i in $(seq 1 90); do
          if ${pkgs.iw}/bin/iw dev wlP4p1s0 link 2>/dev/null | grep -q Connected; then
            exec ${pkgs.iw}/bin/iw phy phy0 wowlan enable magic-packet
          fi
          sleep 2
        done
        echo "wowlan: no association" >&2
        exit 1
      '';
    };
  };

  imports = [
    ./npu.nix
    ./npu-load.nix  # publish real CDSP utilization to /run/npu-load for btop (T8)
    ./btop.nix    # btop with an Adreno (msm) GPU backend, notes/btop-gpu.md
    ./llm.nix     # llama.cpp CPU (Oryon i8mm) + Vulkan, notes/npu-cpu-extras.md
    ./ec-fan.nix  # userspace EC feeder, off by default: the acer-aspire-ai-ec driver feeds in kernel
    ./speaker-protect.nix  # high-pass + limiter sink in front of the speakers
    ./mic-nr.nix  # "Microphone (noise suppressed)" default source: echo-cancel + HPF + DeepFilterNet
    ./power-profiles.nix  # KDE power profiles via TuneD + tuned-ppd (sysfs cpufreq/GPU caps), notes/power-profiles.md
    ./gpu.nix     # OpenCL (rusticl) ICD + vulkan-tools/clinfo/drm_info, notes/gpu-features.md
    ./watchdog.nix  # SBSA (Gunyah) hw watchdog via systemd + panic/lockup reboot policy
    ./hid-kbd.nix   # mic-mute key + mic/airplane LEDs (hid-acer-aspire-kbd)
    ./camtune.nix  # libcamera SoftISP tuning file for the OV05C10 webcam, notes/camtune.md
    ./ir-camera.nix  # IR camera as /dev/video-ir (Y10) + ir-camera-setup
    ./libcamera-mono.nix  # libcamera SoftISP mono path: IR camera for PipeWire/browsers
    ./v4l2-cameras.nix  # webcam + IR camera as V4L2 devices (v4l2loopback, on demand)
    ./suspend.nix   # s2idle default + ramoops/systemd-pstore crash logs, notes/suspend.md
    ./battery.nix   # charge limit: upower CHARGE_LIMIT, optional boot default (aspire.battery.chargeLimit)
    ./el2.nix       # opt-in EL2/KVM specialisation (slbounce + qebspil)
    ./hibernate.nix # opt-in hibernation (S4): snapdragon.hibernate.enable, docs/hibernate.md
    ./iris.nix      # ffmpeg with the V4L2 encoder-input copy fix (720p/1080p h264/hevc_v4l2m2m)
    ./hdmi-lanes.nix # EXPERIMENT: hdmi-lanes-normal boot entry (HDMI PHY lane order)
    ./speaker-vi.nix # EXPERIMENT: spk-protect boot entry (DSP speaker protection, V/I feedback)
  ];

  aspire.hdmiLaneTest.enable = lib.mkDefault true;
  aspire.speakerVi.enable = lib.mkDefault true;

  # EL2 boot entry: DTB/driver packages come from this flake; the DSP
  # firmware for qebspil is the same optional vendor firmware as above.
  aspire.el2.dspFirmware = lib.mkIf haveBlobs acerFirmware;

  hardware.deviceTree = {
    enable = true;
    name = "qcom/x1p42100-acer-aspire-14-ai.dtb";
    filter = "x1p42100-acer-aspire-14-ai.dtb";
  };

  hardware.firmware = [
    pkgs.linux-firmware
  ] ++ lib.optional haveBlobs acerFirmware ++ [
    wlanBoardFix
    audioTopology    # qcom/x1e80100/X1E80100-ACER-Aspire-14-AI-tplg.bin (Romulus)
  ];

  # Regulatory domain: Denmark. wireless-regdb's signed regulatory.db is what
  # cfg80211 loads (NetworkManager already turns this on; stated here because
  # we rely on it). cfg80211 is a module in this kernel, so its default domain
  # goes in modprobe.d. NetworkManager/iwd have no country setting of their own.
  # The WCN7850 wiphy is self-managed: its firmware picks the country itself
  # (11d/AP country IE; it already reported DK), and this kernel lacks
  # CONFIG_ATH_REG_DYNAMIC_USER_REG_HINTS, so ath12k does not forward user
  # hints to the firmware. This sets the global cfg80211 domain (`iw reg get`
  # "global", was world 00) for everything else.
  hardware.wirelessRegulatoryDatabase = true;
  boot.extraModprobeConfig = ''
    options cfg80211 ieee80211_regdom=DK
  '';
  boot.initrd.extraFirmwarePaths = map (f: "${fwDir}/${f}") fwFiles;

  # Separate ESP on the Linux side. The firmware boot entry "NixOS" was created
  # from Windows with bcdedit (BIOS UI ignores USB keyboards); keep NixOS from
  # rewriting NVRAM so that entry stays as is.
  boot.loader = {
    systemd-boot.enable = true;
    systemd-boot.configurationLimit = 5;
    # no menu wait: boot the default at once; hold a key (e.g. space) at power-on for the menu
    timeout = 0;
    efi.canTouchEfiVariables = false;
  };

  fileSystems."/" = {
    device = "/dev/disk/by-label/aspire-root";
    fsType = "ext4";
  };
  fileSystems."/boot" = {
    device = "/dev/disk/by-label/ASPIRE_ESP";
    fsType = "vfat";
    options = [ "fmask=0077" "dmask=0077" ];
  };

  zramSwap.enable = true;

  networking.networkmanager.enable = true;
  time.timeZone = "Europe/Copenhagen";
  # English messages, Danish/metric formats, but "." as the decimal separator
  # (no glibc locale combines metric + Danish formats + "."; en_DK/da_DK use ",").
  i18n.defaultLocale = "en_US.UTF-8";
  i18n.extraLocaleSettings = {
    LC_NUMERIC = "C.UTF-8";          # 1234.5 (".", no grouping)
    LC_TIME = "en_DK.UTF-8";         # 2026-12-02 22:51:47, 24 h, Monday first
    LC_MEASUREMENT = "en_DK.UTF-8";  # metric
    LC_PAPER = "en_DK.UTF-8";        # A4
    LC_MONETARY = "en_DK.UTF-8";     # DKK (glibc formats money with "," here)
    LC_ADDRESS = "en_DK.UTF-8";
    LC_TELEPHONE = "en_DK.UTF-8";
    LC_NAME = "en_DK.UTF-8";
  };

  hardware.bluetooth.enable = true;
  security.rtkit.enable = true;  # realtime priority for PipeWire
  services.upower.enable = true;



  # Remote access from the dev host: ssh botmain@botsnap.local
  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
    };
  };
  services.avahi = {
    enable = true;
    nssmdns4 = true;
    publish = { enable = true; addresses = true; };
  };

  # Fallback console without the laptop's own networking: the ESP32-C3
  # "aspire-bridge" (firmware/esp-bridge) sits on a laptop USB port as a CDC-ACM
  # serial device and relays it over Wi-Fi TCP :23 / BLE UART to the dev host.
  # Start a login prompt whenever an Espressif (VID 303a) ttyACM shows up.
  services.udev.extraRules = ''
    SUBSYSTEM=="tty", KERNEL=="ttyACM[0-9]*", ATTRS{idVendor}=="303a", TAG+="systemd", ENV{SYSTEMD_WANTS}+="serial-getty@%k.service"
    # libcamera SoftISP buffers (see the webcam section below). npu.nix already
    # makes /dev/dma_heap/system root:fastrpc 0660; add the video group as an
    # ACL instead of a second GROUP= (which would silently override one of them).
    SUBSYSTEM=="dma_heap", KERNEL=="system", RUN+="${pkgs.acl}/bin/setfacl -m g:video:rw $env{DEVNAME}"
    # USB runtime PM "auto" only for the internal card reader's controller
    # (a200000, nothing is ever plugged in or out there): idle, its GDSC and
    # master/AXI clocks go off after 5 s and a card access wakes it. The
    # external USB-A/USB-C controllers stay "on": suspended, they missed a
    # plug-in (a USB Ethernet adapter on a400000 was never enumerated).
    SUBSYSTEM=="platform", KERNEL=="a200000.usb", ATTR{power/control}="auto"
    SUBSYSTEM=="platform", DEVPATH=="*/a200000.usb/xhci-hcd.*", ATTR{power/control}="auto"
    # QMP combo PHYs: the driver forbids runtime PM by default. A PHY its
    # controller holds (USB-C ports, host mode) stays active anyway; the unused
    # third one (fdf000) suspends and, with patch 2656, its GDSC powers off.
    SUBSYSTEM=="platform", DRIVER=="qcom-qmp-combo-phy", ATTR{power/control}="auto"
  '';
  boot.kernelModules = [ "cdc_acm" "system_heap" ];  # system_heap: webcam SoftISP, below

  # Offload RCU callbacks to kthreads on every CPU. The kernel has RCU_LAZY=y, but lazy
  # callbacks only apply to offloaded CPUs. Measured idle with the screen off, same uptime:
  # arch_timer 1481 -> 319 IRQ/s, context switches 1576 -> 524/s, rcu wakeups 68 -> 16/s.
  boot.kernelParams = [ "rcu_nocbs=all" ];

  environment.systemPackages = with pkgs; [
    git vim htop pciutils usbutils mesa-demos dtc iw efibootmgr alsa-utils
    libcamera  # `cam -l` / `cam -c1 --capture` for the front webcam
    v4l-utils  # media-ctl / v4l2-ctl
  ];

  # Patched UCM (Acer match) for WirePlumber/PipeWire and CLI tools (alsaucm).
  environment.sessionVariables.ALSA_CONFIG_UCM2 = ucmDir;
  systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = ucmDir;
  systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = ucmDir;

  # Front webcam. PipeWire's libcamera SPA plugin is
  # built in on aarch64 and WirePlumber's libcamera monitor is on by default,
  # so apps get the camera through libcamera's simple pipeline + SoftISP.
  # Hide the raw CAMSS V4L2 nodes (Bayer, no ISP) from the V4L2 monitor so
  # apps don't offer a dozen unusable "cameras".
  services.pipewire.wireplumber.extraConfig."50-hide-camss-v4l2" = {
    "monitor.v4l2.rules" = [
      {
        # (old note) Match on udev-monitor properties: create-device.lua evaluates the
        # rules before the SPA device opens the node, so api.v4l2.cap.driver
        # (filled in by the SPA device later) never matches here.
        # device.product.name is udev's ID_V4L_PRODUCT (the V4L2 card name).
        # Node-level: WirePlumber 0.5.17's create-device.lua never advances its event after a
        # "device.disabled" match, which stalled every later event (no libcamera camera, audio
        # profile stuck "off", no speaker sink) in gen 9. Nodes carry api.v4l2.cap.driver.
        matches = [ { "api.v4l2.cap.driver" = "qcom-camss"; } ];
        actions.update-props."node.disabled" = true;
      }
    ];
  };

  # dma-buf provider for libcamera's SoftISP (DmaBufAllocator tries
  # /dev/dma_heap/{linux,cma,system}, then /dev/udmabuf). CONFIG_DMABUF_HEAPS_SYSTEM
  # is =m and nothing loads it, so there is no /dev/dma_heap at all; and
  # /dev/udmabuf is root:kvm + a uaccess ACL, which only the active seat user
  # gets (not WirePlumber in an SSH/linger session). Give the system heap to
  # the video group instead (udev ACL rule above, module loaded via
  # boot.kernelModules above); udmabuf stays as systemd sets it (kvm + uaccess).

  nix.settings = {
    experimental-features = [ "nix-command" "flakes" ];
    trusted-users = [ "root" "@wheel" ];  # lets the dev host push closures over SSH
    extra-substituters = [ "https://tokoro.cachix.org" ];
    extra-trusted-public-keys = [
      "tokoro.cachix.org-1:ELJbO4Qp3QtnUmo2TcIKf3bhkF4vzy5OXl2vCOkUK2k="
    ];
    max-jobs = 2;
  };

  system.stateVersion = "26.11";
}
