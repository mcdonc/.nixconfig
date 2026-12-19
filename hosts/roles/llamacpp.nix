{ config, lib, pkgs, pkgs-unstable, ... }:

# llama.cpp server (llama-server). Currently serving Llama 3.1 8B
# Instruct (Q4_K_M, 4.6GB) fully GPU-offloaded — sized so the model
# and the KDE Wayland desktop coexist on the RTX 3060 12GB: ~5.2GB
# VRAM total leaves ~7GB for the compositor and apps. The previous
# tenant, GLM-4.7-Flash (UD-Q3_K_XL, hybrid CPU/GPU MoE), peaked at
# 11.4GB and starved kwin of buffers while llama-server ran; its
# tuning history is kept below for the day it comes back as a
# desktop-free workload.
#
# The id matches the guild's production catalog entry
# (inferguild deploy/catalog.json: llama3.1-8b-q4, tier t2, context
# 16384) — only cataloged ids are offered, and the beadle hashes the
# file in place against the catalog's signed artifact set.
#
# Model: bartowski/Meta-Llama-3.1-8B-Instruct-GGUF
#   /var/lib/llama/Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf
#   (sha256 7b064f5842bf9532c91456deda288a1b672397a54fa729aa665952863033557c)
#
# GLM-4.7-Flash tuning history (keithmoon, RTX 3060 12GB + 36c/72t Xeon, ~10.6GB free VRAM):
#   Benchmarked 2026-12-13 with llama-cpp 1.0.0 (nixos-26.11), short-prompt
#   generation (300 tok), 32K ctx, flash-attn on:
#     n-cpu-moe 23/threads 32: 30.7 tok/s   (VRAM total 11.1GB)
#     n-cpu-moe 25/threads 32: 32.5 tok/s   (VRAM total 10.6GB)
#     n-cpu-moe 28/threads 32: 31.8 tok/s
#     n-cpu-moe 35/threads 32: 24.4 tok/s   (VRAM total  8.1GB)
#     n-cpu-moe 25/threads 40: 33.3 tok/s   (VRAM total 10.6GB)
#     n-cpu-moe 25/threads 48: 33.4 tok/s   (no further gain, hogs cores)
#   plus KV q8_0 + --ubatch-size 2048 (both adopted): gen 34.0 tok/s,
#   prefill 366 tok/s @ 613-tok prompts, VRAM total 10.2GB  <-- chosen.
#     (ub 4096: prefill 470 tok/s but gen drops to ~30.8 tok/s - not adopted.
#      ngram-mod spec decoding: net ~10% SLOWER here, prefill 2.7x slower on
#      short prompts - not adopted. MoE needs long verbatim repetition to win.)
#   128K context (2026-12-13, adopted): the model is 202K-native; 32K was
#   only a VRAM choice. At q8_0 KV, 128K costs ~3.6GB VRAM, paid for by
#   raising n-cpu-moe 25 -> 33. Measured: gen 28.4 tok/s fresh ctx,
#   19.5 tok/s with 30K resident, prefill 367 tok/s @ 30K prompt (83s;
#   slot cache makes follow-up turns cheap), VRAM total 11.4GB (0.9GB
#   headroom - raise n-cpu-moe a notch if desktop GL apps complain).
#   --cache-reuse 512 lets the server reuse KV chunks across shifted
#   prompts (coding agents re-sending edited context), via KV shifting.
#   n-cpu-moe 19 or lower fails to load (KV cache + buffers don't fit VRAM).
#   Note: more GPU experts is *slower* at batch 1 (per-expert kernel launch
#   latency dominates); ~25 is the sweet spot on this box.
#   MTP speculative decoding experiment (2026-12-13, also on 1.1.1):
#     meshllm/GLM-4.7-Flash-MTP-Q4_K_M.gguf (18.9GB, sha256
#     a8ac2719ab97d1d3a589b0efd834ed2abb5830ee9a649d98e31d30d1669607a2)
#     has the native MTP layer as blk.47 and DOES load in llama.cpp 1.1.1
#     with --spec-type draft-mtp (acceptance 0.44-0.67, mean len 2.3-3.0).
#     Measured (n-cpu-moe 30): gen 27.0 tok/s base -> 31.9 with MTP (+18%),
#     prefill 287 tok/s, VRAM total 11.6GB. Kept as an OPTION, not the
#     default: vs UD-Q3_K_XL it is ~2% slower gen, 32% slower prefill and
#     1.4GB tighter on VRAM (desktop-hostile), in exchange for Q4_K_M-level
#     quant quality. To flip the service to it, change `model` below to
#     /var/lib/llama/GLM-4.7-Flash-MTP-Q4_K_M.gguf, --n-cpu-moe 25 -> 30 and
#     add "--spec-type draft-mtp".
#   - --min-p 0.01 per unsloth's GLM-4.7-Flash recommendation.
#   - --jinja makes llama-server use the GGUF's embedded chat template
#     (tool calling etc.).
#
# API: OpenAI-compatible at http://keithmoon:8081/v1
#   curl http://localhost:8081/v1/chat/completions -d '{
#     "model": "llama3.1-8b-q4", "messages": [{"role":"user","content":"hi"}]}'

let
  # nixos-unstable tracks llama.cpp 1.1.1 (vs 1.0.0 in nixos-26.11).
  # CUDA build should come from cuda-maintainers cachix.
  llama-cpp-cuda = pkgs-unstable.llama-cpp.override { cudaSupport = true; };
  model = "/var/lib/llama/Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf";
  port = 8081;
in
{
  options.services.llamacpp = {
    enable = lib.mkEnableOption "llama.cpp server (llama-server) on 0.0.0.0:8081";
  };

  config = lib.mkIf config.services.llamacpp.enable {
  # cached CUDA builds of llama-cpp et al (avoids long local nvcc compiles)
  nix.settings = {
    extra-substituters = [ "https://cuda-maintainers.cachix.org" ];
    extra-trusted-public-keys = [
      "cuda-maintainers.cachix.org-1:0dq3bujKpuEPMCX6U4WylrUDZ9JyUG0VpVZa7CNfq5E="
    ];
  };

  users.users.llama = {
    isSystemUser = true;
    group = "llama";
    home = "/var/lib/llama";
    description = "llama.cpp server user";
  };
  users.groups.llama = { };

  systemd.services.llama-server = {
    description = "llama.cpp server - Llama 3.1 8B Instruct";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];

    serviceConfig = {
      User = "llama";
      Group = "llama";
      StateDirectory = "llama";
      ExecStart = lib.concatStringsSep " " [
        "${llama-cpp-cuda}/bin/llama-server"
        "--host 0.0.0.0"
        "--port ${toString port}"
        "--model ${model}"
        "--alias llama3.1-8b-q4"
        "--ctx-size 16384"
        "--n-gpu-layers 99"
        "--threads 40"
        "--cache-type-k q8_0"
        "--cache-type-v q8_0"
        "--ubatch-size 2048"
        "--flash-attn on"
        "--jinja"
        "--cache-reuse 512"
      ];
      Restart = "on-failure";
      RestartSec = 5;
      # CUDA needs writable+executable memory (JIT/PTX)
      MemoryDenyWriteExecute = false;
    };
  };
  };
}
