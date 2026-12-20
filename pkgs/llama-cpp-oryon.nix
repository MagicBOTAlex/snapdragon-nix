# llama.cpp (CPU + Vulkan/turnip) tuned for the Snapdragon X1 Oryon cores.
#
# nixpkgs' llama-cpp builds every ggml CPU variant and picks one at runtime.
# On aarch64-linux the variants that have i8mm (MATMUL_INT8) all require SVE
# as well, and Oryon has no SVE, so stock nixpkgs ends up on armv8.2_2
# (dotprod + fp16) and never uses the i8mm (SMMLA) Q4_0/Q8_0 repack kernels.
# Build a single CPU backend for armv8.6-a (+fp16 +dotprod +i8mm +bf16)
# instead. Oryon = Armv8.7; the flags match /proc/cpuinfo (asimddp, i8mm,
# bf16, asimdhp). Not portable to pre-v8.6 Arm cores (illegal instruction).
# No source patch, only build options (lab/notes/npu-cpu-extras.md §3).
#
# On a llama-cpp update: check that GGML_CPU_ARM_ARCH and
# cpuArchDynamicDispatch still exist, and whether ggml now ships an i8mm
# variant without SVE (then the stock package already uses i8mm on Oryon and
# this override can go). llama-bench on CPU should stay at about +14 % prompt
# processing over the stock package.
{ llama-cpp, lib }:
let
  patchedFor = "0.4.1";
  guard = import ./version-guard.nix { inherit lib; } {
    name = "llama-cpp-oryon";
    package = llama-cpp;
    inherit patchedFor;
    where = "pkgs/llama-cpp-oryon.nix";
    check = "Check that GGML_CPU_ARM_ARCH and cpuArchDynamicDispatch still exist and whether ggml now has an i8mm CPU variant without SVE (then this override is not needed).";
  };
in
guard (
  (llama-cpp.override {
    vulkanSupport = true;
    cpuArchDynamicDispatch = false;
  }).overrideAttrs
    (old: {
      pname = "llama-cpp-oryon";
      cmakeFlags = (old.cmakeFlags or [ ]) ++ [
        (lib.cmakeFeature "GGML_CPU_ARM_ARCH" "armv8.6-a+fp16+dotprod+i8mm+bf16")
      ];
    })
)
