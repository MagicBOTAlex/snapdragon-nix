#!/usr/bin/env bash
# Apps SMMU state for one stream ID (needs iomem=relaxed): smmu.sh [SID=0x1c00]
B=$(nix build --no-link --print-out-paths nixpkgs#busybox 2>/dev/null)/bin/busybox
S=$((0x15000000)); SID=$(( ${1:-0x1c00} ))
r(){ sudo $B devmem $(( $1 )) 32; }
idr1=$(r $((S+0x24))); pgshift=$(( (idr1 >> 31) & 1 ? 16 : 12 )); numpagendxb=$(( (idr1 >> 28) & 7 )); numpage=$(( 1 << (numpagendxb + 1) ))
cbbase=$(( S + (numpage << pgshift) ))
echo "sCR0=$(r $S) sGFSR=$(r $((S+0x48))) IDR1=$idr1 pgshift=$pgshift numpage=$numpage cbbase=$(printf %#x $cbbase)"
for i in $(seq 0 116); do
  smr=$(r $((S+0x800+4*i))); v=$(( smr >> 31 & 1 )); id=$(( smr & 0xffff )); mask=$(( (smr >> 16) & 0x7fff ))
  [ $v = 1 ] || continue
  (( (id & ~mask) == (SID & ~mask) )) || continue
  s2cr=$(r $((S+0xc00+4*i))); type=$(( (s2cr >> 16) & 3 )); cb=$(( s2cr & 0xff ))
  echo "SME[$i] SMR=$smr id=$(printf %#x $id) mask=$(printf %#x $mask) S2CR=$s2cr type=$type cb=$cb"
  [ $type = 0 ] || continue
  c=$(( cbbase + (cb << pgshift) ))
  echo "  CB$cb SCTLR=$(r $c) TCR=$(r $((c+0x30))) TTBR0=$(r $((c+0x24)))$(r $((c+0x20)) | cut -c3-) MAIR0=$(r $((c+0x38))) FSR=$(r $((c+0x58))) FAR=$(r $((c+0x64)))$(r $((c+0x60)) | cut -c3-) CBAR=$(r $((S+0x1000+4*cb)))"
done
