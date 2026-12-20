# Local LLM baseline: llama.cpp with the Vulkan backend (Adreno X1-45, Mesa
# turnip) and a CPU backend built for the Oryon cores (i8mm). The Hexagon NPU
# backend (ggml-hexagon) needs Qualcomm's Hexagon SDK and is not built here;
# see notes/npu-cpu-extras.md.
#
#   llama-bench -m model.gguf -ngl 99        # Vulkan (GPU)
#   llama-bench -m model.gguf -dev none -t 8 # CPU only
{ pkgs, ... }:
{
  environment.systemPackages = [
    (pkgs.callPackage ../pkgs/llama-cpp-oryon.nix { })
  ];
}
