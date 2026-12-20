#!/usr/bin/env bash
# VBIF (display memory port) halt registers: vbif.sh [show|axi-release|xin-release]
B=$(nix build --no-link --print-out-paths nixpkgs#busybox 2>/dev/null)/bin/busybox
V=0xaeb0000; r(){ sudo $B devmem $(( V + $1 )) 32; }; w(){ sudo $B devmem $(( V + $1 )) 32 $2; }
show(){ echo "XIN_HALT_CTRL0=$(r 0x200) CTRL1=$(r 0x204) AXI_HALT_CTRL0=$(r 0x208) CTRL1=$(r 0x20c)"; }
case ${1:-show} in
  show) show ;;
  axi-release) show; w 0x208 1; sleep 0.05; w 0x208 0; sleep 0.05; show ;;
  xin-release) show; w 0x200 0xffff; sleep 0.05; w 0x200 0; sleep 0.05; show ;;
esac
