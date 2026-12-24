{ config, lib, pkgs, ... }:

# Radiance (StillDeadcode/radiance) — AMD-first C++20/HIP inference server.
# One process/port speaking OpenAI, Anthropic, vLLM and llama-server APIs,
# with first-class RDNA4 gfx1201 support (libr4d) — which is why it serves
# the R9700 here (llama.cpp's CUDA build is useless on this card now).
#
# Model: rkcth/Qwen4-35B-A3B-Radiance-IQ4R-v4 (.rad container, Qwen4-35B-A3B
# MoE with the bundled RadixArk DFlash2 drafter). Quant choice for a
# desktop-shared 32GB card (measured on 1x R9700, Radiance v2.5.0, per the
# model card):
#   IQ8R        35.1 GiB GPU — doesn't fit (tp2 only)
#   IQ6R        29.0 GiB GPU — ~3GB headroom, kwin-starvation territory
#   IQ5R        ~25 GiB GPU  — ~7GB headroom
#   IQ4R-v4     21.1 GiB GPU — ~11GB headroom for KDE/Davinci + KV  <-- this
#   IQ3R-v4     17.5 GiB GPU — fits but measurably worse (KL 0.049 vs 0.026)
# IQ4R-v4 keeps BF16 for the sensitive layers: vs IQ8R it is only -0.82pp
# avg over 4 benchmarks (BFCL 90.25%, AIME 80.0%), PPL +0.38% vs BF16, and
# 30/30 on 256K needle-in-haystack. Measured decode: 228.4 tok/s c=1 with
# DFlash2 (num-speculative-tokens 3). The 19.07 GiB PLE n-gram table is
# host-RAM mapped, so it does not eat VRAM.
# max-model-len 327680, max-num-seqs 2: the desktop agent (pi) kept
# truncating mid-thinking at 32K, so the window walked 32K -> 64K ->
# 128K -> 256K (inferguild #198; the guild signed the 256K contract
# as catalog v5, #199) -> 320K. The 320K step is paid for out of VRAM
# slack, not by shrinking the desktop: at steady state the card runs
# ~28999/32624 MiB with radiance at 26858 and the open apps
# (kwin/plasma/firefox/zoom/slack) at ~2.1 GiB, so ~3.5 GiB sits free
# — radiance's i8 KV never claimed it because both pools were at their
# configured ceiling (the budget's `unusable` line). KV costs 10.70
# KiB a token, so 2x320K (655360 slots) lifts the pool ~5.61 -> ~7.0
# GiB (+~1.4 GiB) and still leaves ~2.1 GiB unclaimed for the KDE
# Wayland desktop — clear of the GLM-4.7-Flash starvation floor with
# no app closed; the ceiling on this route is the free slack (~3.5
# GiB), past which the only source would be the apps' ~2.1 GiB.
# Caveat: 320K is past this deployment's previously validated 256K
# window (the model itself is natively 1M-context, so this is a KV
# allocation question, not a model-capability one); watch the first
# long-context turn for quality drift or a startup rejection. The
# fallback that spends the same headroom on concurrency instead of
# window is max-num-seqs 2 -> 3. The model card claims 30/30 on 256K
# needle-in-haystack at this quant. The 2.12.0 startup memory report
# on this card — desktop running — is the receipt: static weights
# 4.03 + experts 15.16 GiB, KV pool 3.18 GiB "backs 4 sequences all
# at 65536 tokens — the worst case", and 7.84 GiB unusable because
# both sides were at their ceiling. Doubling context only doubles
# the token-scaling tiers (kv_attn 2.52 + kv_qsa_bkey 0.16 GiB per
# doubling), so the pool tracks total KV slots, not the window:
# 4x128K and 2x256K are the same 524288 slots and the same ~5.9 GiB
# pool, paid out of the unusable slack. At 2x256K the card backs two
# full-length 256K sessions and ~5.2 GiB stays unclaimed for the KDE
# Wayland desktop, DaVinci Resolve (CPU-only on AMD anyway) and
# Steam — the GLM-4.7-Flash starvation history in llamacpp.nix is
# the cautionary tale, but this time the slack is measured, not
# feared. Back at 4 seqs this window would double the pool to ~8.6
# GiB and spend the slack to ~2.5 GiB; a squeezed game gets relief
# from max-num-seqs: 1 (per-sequence GDN state scales with the seq
# count) before touching the window.
#
# checkpoint-slots 32 (was 0): at 0 the linear-attention layers have
# nothing to resume from, so every repeated long prefix re-prefills in
# full — at 128K that is seconds-to-a-minute per turn (GUIDE: 29K prefix,
# 3.4 s TTFT at 0 slots vs 0.07 s at 32 on one R9700). 32 slots ≈ 2 GiB
# pinned host RAM on this model at tp1; the KFD queue-eviction stall
# territory is ~320 slots / ~20 GiB, nowhere near.
#
# The official deployment is Docker (bundles gfx1201 kernels, so no host
# ROCm is needed; host just needs amdgpu with /dev/kfd + /dev/dri). No
# upstream flake exists, so this mirrors deploy/compose/tp1.yaml:
# host networking, /dev/kfd + /dev/dri with render/video GIDs, pinned
# seccomp profile (Docker's default refuses the io_uring + mbind calls
# the PLE table reads and the ROCm runtime make), memlock ulimit, 60s
# stop grace, /health healthcheck.
#
# Image pinned to 2.12.0 (IQ4R-v4 needs >= v2.5.0). No flake exists
# upstream; if one appears, replace the container with it.
#
# API: OpenAI-compatible on http://keithmoon:8000/v1 — KEYLESS for now:
# the guild daemon meters a plain HTTP engine (probes GET /slots and
# self-benchmarks a generation) and cannot speak an engine API key
# yet (#153, "attach to a key-protected engine", parked). The key
# gate made the node unhealthy — radiance logged 401s on every probe.
# Same posture as the old llama-server (0.0.0.0, no key). When #153
# lands, re-wire server.api-key-env (the generation is already in the
# fetch script's history) and pi's local provider.
#   curl -s localhost:8000/v1/chat/completions \
#     -d '{"model":"qwen4-35b-a3b-iq4r-v4-df2","messages":[{"role":"user","content":"hi"}]}'
# NOTE: wired into the inferguild catalog via the proposal flow (#119):
# services.guild on this host declares the rad container + path, the
# daemon hashed and proposed it, and the founder blessed it by hand
# (deploy/catalog.json v2, tier t4, 10c0427).

let
  modelName = "qwen4-35b-a3b-iq4r-v4-df2";
  modelSha256 = "49b3919df45b9525937a4838c6253b42c50dadf93915e6b0a4bc8c069a23ec25";
  # Pinned from deploy/compose/seccomp-radiance.json at the image's tag:
  # Docker's default profile refuses io_uring (n-gram table reads) and
  # mbind/set_mempolicy (ROCm host-memory NUMA binding).
  seccompProfile = pkgs.fetchurl {
    url = "https://codeberg.org/StillDeadcode/radiance/raw/tag/v2.12.0/deploy/compose/seccomp-radiance.json";
    sha256 = "1kxzl9jsywd2jj09cc5bs9xm2x81cq1kbw4lmp6z713qi4mmxm7j";
  };
  radianceYaml = pkgs.writeText "radiance.yaml" ''
    server:
      host: 0.0.0.0
      port: 8000
    models:
      ${modelName}:
        model: /models/${modelName}.rad
        tp: 1
        kv-cache-dtype: i8
        num-speculative-tokens: 3
        checkpoint-slots: 32
        max-model-len: 327680
        max-num-seqs: 2
        # Host-RAM tier for evicted prefix-cache blocks. Without it the
        # host tier is off and an evicted conversation's KV is dropped;
        # with it, evicted KV is kept in host RAM so a returning
        # conversation hits its prefix instead of re-prefilling. 4 GiB
        # ~ 1.5 full 256K sessions of evicted KV; well clear of the KFD
        # pin-stall zone (~73 GiB host RAM free).
        prefix-cache-mib: 4096
  '';
in
{
  options.services.radiance = {
    enable = lib.mkEnableOption "Radiance inference server (Qwen4-35B-A3B on the R9700)";
  };

  config = lib.mkIf config.services.radiance.enable {
    virtualisation.docker.enable = true;
    virtualisation.oci-containers.backend = "docker";

    # Idempotent, resumable fetch of the .rad container (40.5 GiB) with
    # sha256 verification against the repo's published SHA256SUMS. A
    # .verified stamp (sha + size + mtime) skips re-hashing an unchanged
    # file: the boot-time full hash was ~4 minutes (cold ARC read of the
    # whole container) gating docker-radiance — and the pi agent's engine
    # — behind it; the stamp collapses that window to the VRAM load.
    systemd.services.radiance-model-fetch = {
      description = "Radiance — fetch/verify Qwen4-35B-A3B IQ4R-v4 .rad container";
      before = [ "docker-radiance.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        StateDirectory = "radiance";
      };
      script = ''
        set -eu
        dir=/var/lib/radiance/models
        file=''${dir}/${modelName}.rad
        stamp=''${dir}/${modelName}.verified
        ${pkgs.coreutils}/bin/mkdir -p "$dir"

        # Fast path: the stamp records the sha256 this unit last verified
        # plus the file's size and mtime at that moment. Any real change
        # to the file moves its size or mtime and falls back to the full
        # hash; a new modelSha256 in this module invalidates the stamp;
        # a failed or resumed download never stamps. Only deliberate
        # in-place forgery that preserves both size and mtime slips past
        # — accidental bit-rot is ZFS's own checksumming's job.
        if [ -f "$file" ] && [ -f "$stamp" ]; then
          read -r sha size mtime < "$stamp" || sha=""
          if [ "$sha" = "${modelSha256}" ] \
              && [ "$size" = "$(${pkgs.coreutils}/bin/stat -c %s "$file")" ] \
              && [ "$mtime" = "$(${pkgs.coreutils}/bin/stat -c %Y "$file")" ]; then
            echo "model present, stamp verified (sha256 $sha, size/mtime unchanged)"
            exit 0
          fi
        fi

        if [ -f "$file" ] && [ "$(${pkgs.coreutils}/bin/sha256sum "$file" | cut -d' ' -f1)" = "${modelSha256}" ]; then
          echo "model present, sha256 verified"
        else
          ${pkgs.curl}/bin/curl -fL -C - --retry 8 --retry-delay 10 \
            -o "$file" \
            "https://huggingface.co/rkcth/Qwen4-35B-A3B-Radiance-IQ4R-v4/resolve/main/${modelName}.rad"
          echo "${modelSha256}  $file" | ${pkgs.coreutils}/bin/sha256sum -c -
        fi

        printf '%s %s %s\n' "${modelSha256}" \
          "$(${pkgs.coreutils}/bin/stat -c %s "$file")" \
          "$(${pkgs.coreutils}/bin/stat -c %Y "$file")" > "$stamp"
      '';
    };

    # Ordering: docker-radiance (generated by oci-containers) must wait for
    # a verified model; if the fetch fails the server must not start into a
    # model-not-found restart loop.
    systemd.services."docker-radiance" = {
      requires = [ "radiance-model-fetch.service" ];
      after = [ "radiance-model-fetch.service" ];
    };

    virtualisation.oci-containers.containers.radiance = {
      image = "stilldeadcode/radiance:2.12.0";
      autoStart = true;
      # Same user the compose file expects (files it writes stay owned),
      # with the GPU device groups added on top.
      user = "1000:1000";
      extraOptions = [
        "--network=host"
        "--init"
        "--device=/dev/kfd"
        "--device=/dev/dri"
        "--group-add=303" # render
        "--group-add=26"  # video
        "--ulimit=memlock=-1"
        "--security-opt=seccomp=${seccompProfile}"
        "--stop-timeout=60"
        "--health-cmd=busybox wget -q -O /dev/null http://127.0.0.1:8000/health"
        "--health-interval=30s"
        "--health-timeout=5s"
        "--health-retries=3"
        "--health-start-period=15m"
      ];
      environment = {
        # The card the fleet runs on, by index (single R9700 at 84:00.0).
        ROCR_VISIBLE_DEVICES = "0";
      };
      volumes = [
        "/var/lib/radiance/models:/models:ro"
        "${radianceYaml}:/etc/radiance/radiance.yaml:ro"
      ];
      cmd = [ "--config" "/etc/radiance/radiance.yaml" ];
    };
  };
}
