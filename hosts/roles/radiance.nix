{ config, lib, pkgs, ... }:

# Radiance (StillDeadcode/radiance) — AMD-first C++20/HIP inference server.
# One process/port speaking OpenAI, Anthropic, vLLM and llama-server APIs,
# with first-class RDNA4 gfx1201 support (libr4d) — which is why it serves
# the R9700 here (llama.cpp's CUDA build is useless on this card now).
#
# ## Model switching (services.radiance.model)
#
# The card's 32 GiB cannot hold two of these containers at once (Qwen4's
# IQ4R-v4 sits at ~21.1 GiB of weights + KV, Muse Glimmer 1.5's IQ4R at
# ~19.9 GiB on-card + 2.5 GiB embedding in host RAM), so the registry
# below serves ONE model per boot, selected by services.radiance.model:
#
#   qwen4         (default) Qwen4-35B-A3B IQ4R-v4 + DFlash2, rkcth .rad
#   muse-glimmer          Muse Glimmer 1.5 30B IQ4R + DFlash2, Danielkgr .rad
#
# Switching = set services.radiance.model in hosts/keithmoon.nix and
# nixos-rebuild switch. The fetch unit downloads the newly selected
# container before the server starts (22.44 GiB for muse-glimmer the
# first time); with fetchAllModels (default true) the other registry
# entries are pre-fetched best-effort in the same oneshot, so once
# everything is on disk a switch back and forth is instant (the .verified
# stamps skip re-hashing). NOTE: switching restarts docker-radiance and
# drops any live session (including a pi agent talking through this
# engine). The inferguild declaration in hosts/keithmoon.nix
# (services.guild.models / parallel) pins the served model + concurrency
# and does NOT follow this switch — update it in the same change if the
# guild should meter the new model.
#
# ## Qwen4-35B-A3B (rkcth container)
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
# ## Muse Glimmer 1.5 30B (Danielkgr container)
#
# Model: Danielkgr/Muse-Glimmer-1.5-30B-IQ4R-Radiance (.rad container —
# Meta Superintelligence Labs' dense 30B agentic/coding model, text +
# image + video input, native 1M+ context; the container bundles the
# tokenizer, the official DFlash2 assistant and the BF16 vision tower).
# IQ4R community conversion: GPTQ over all 364 projections against
# BF16 activation stats (79K tokens of code/docs/tool dialogue); 22.44
# GiB file, 19.93 GiB weights on-card, 2.50 GiB token embedding mapped
# to host RAM. Measured on 1x R9700 (this card's model, gfx1201 —
# Radiance 2.10.0, i8 KV, 262144 ctx, 8 seqs, 2048 batch, spec 15,
# per the model card): 19.93 GiB weights + ~9.8 GiB KV (5.7 full-length
# sessions), peak 31.49 GiB; 56-58 tok/s pooled generation on a
# 94.9K-token coding session, 43.5 s first prompt, 0.92 s median
# returning prompt with the prefix cache, 31% draft acceptance.
# Fidelity: KL 0.108 nats vs BF16, 91.36% top-1 agreement (IQ8R is
# 0.016 / 97.67% but needs two 32 GiB cards). Radiance >= 2.10.0
# serves Muse Glimmer 1.5; imageTag below is 2.13.0 (2026-12-23),
# which adds tool_choice / parallel_tool_calls honoring and spaced-
# ASCII tool-header chatparse for Muse Glimmer — back the tag down if
# forced tool calls misbehave. The conversion lacks Muse 1.5's
# spatial video pooling path; single-image and short-video input work.
#
# The official deployment is Docker (bundles gfx1201 kernels, so no host
# ROCm is needed; host just needs amdgpu with /dev/kfd + /dev/dri). No
# upstream flake exists, so this mirrors deploy/compose/tp1.yaml:
# host networking, /dev/kfd + /dev/dri with render/video GIDs, pinned
# seccomp profile (Docker's default refuses the io_uring + mbind calls
# the PLE table reads and the ROCm runtime make), memlock ulimit, 60s
# stop grace, /health healthcheck.
#
# Image pinned to 2.13.0 (Qwen4 IQ4R-v4 needs >= v2.5.0; Muse Glimmer
# 1.5 needs >= 2.10.0 — both satisfied; 2.13.0 is the Muse Glimmer
# tool_choice/parallel_tool_calls fix). No flake exists upstream; if
# one appears, replace the container with it.
#
# Upstream moved (2026-12-24/25): codeberg.org/StillDeadcode/radiance
# went anonymous-404 (Codeberg's anti-LLM ToS; login-only at best) and
# the project relocated to the author's self-hosted Forgejo at
# git.radiance.stilldeadco.de, repo radiance/radiance-ro. The fetchurl
# below tracks the new forge; its v2.12.0 tag was verified byte-
# identical to the previously cached codeberg.org file before the
# switch, and the v2.12.0 and v2.13.0 seccomp profiles are identical.
# If the forge moves again, the durable artifact is Docker Hub
# (stilldeadcode/radiance) plus a re-pinned seccomp file.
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
  cfg = config.services.radiance;

  # Registry of .rad containers this role can serve. Per entry: file
  # (name under /var/lib/radiance/models), servedName (the model id the
  # OpenAI API exposes — pi's models.json and the guild catalog pin
  # these strings), sha256 + url of the container, and the radiance.yaml
  # model settings. To add a model: add an entry here, extend the
  # services.radiance.model enum, and (optionally) its pi + guild wiring.
  modelRegistry = {
    qwen4 = {
      label = "Qwen4-35B-A3B IQ4R-v4 + DFlash2 (rkcth)";
      file = "qwen4-35b-a3b-iq4r-v4-df2.rad";
      servedName = "qwen4-35b-a3b-iq4r-v4-df2";
      sha256 = "49b3919df45b9525937a4838c6253b42c50dadf93915e6b0a4bc8c069a23ec25";
      url = "https://huggingface.co/rkcth/Qwen4-35B-A3B-Radiance-IQ4R-v4/resolve/main/qwen4-35b-a3b-iq4r-v4-df2.rad";
      # Sizing math: see the Qwen4 section of the header comment.
      settings = {
        tp = 1;
        kv-cache-dtype = "i8";
        num-speculative-tokens = 3;
        checkpoint-slots = 32;
        max-model-len = 327680;
        max-num-seqs = 2;
        # Host-RAM tier for evicted prefix-cache blocks. Without it the
        # host tier is off and an evicted conversation's KV is dropped;
        # with it, evicted KV is kept in host RAM so a returning
        # conversation hits its prefix instead of re-prefilling. 4 GiB
        # ~ 1.5 full 256K sessions of evicted KV; well clear of the KFD
        # pin-stall zone (~73 GiB host RAM free).
        prefix-cache-mib = 4096;
      };
    };
    muse-glimmer = {
      label = "Muse Glimmer 1.5 30B IQ4R + DFlash2 (Danielkgr)";
      file = "Muse-Glimmer-1.5-30B-IQ4R.rad";
      servedName = "muse-glimmer-1.5-30b-iq4r-df2";
      sha256 = "ab4b0d5df3a23d80851ef94325d73519c2d259b972a2940c7cf20bf5e6fb5a09";
      url = "https://huggingface.co/Danielkgr/Muse-Glimmer-1.5-30B-IQ4R-Radiance/resolve/main/Muse-Glimmer-1.5-30B-IQ4R.rad";
      # Settings as measured on 1x R9700 per the conversion's model card
      # (Radiance 2.10.0, i8 KV): see the Muse Glimmer section above.
      # The server gives all free card memory to the KV cache, so
      # max-model-len/max-num-seqs here set the per-session shape, not a
      # hard VRAM ceiling. num-speculative-tokens 15 rides the bundled
      # DFlash2 drafter (31% acceptance); reasoning-effort-map maps the
      # API's max effort onto the model's native xhigh default.
      settings = {
        tp = 1;
        kv-cache-dtype = "i8";
        num-speculative-tokens = 15;
        checkpoint-slots = 32;
        max-model-len = 262144;
        max-num-seqs = 8;
        max-num-batched-tokens = 2048;
        prefix-cache-mib = 4096;
        # Vision: the BF16 perception tower rides in the container; this
        # caps patches per request for image/video input.
        mm-max-patches = 16384;
        # The model's own sampling defaults.
        temp = 1.0;
        top-p = 0.95;
        top-k = 64;
        reasoning-effort-map = {
          max = "xhigh";
        };
        default-max-tokens = 16384;
        max-tokens-cap = 16384;
      };
    };
  };

  active = modelRegistry.${cfg.model};

  # Containers the fetch unit ensures are on disk: the selected model
  # first (its failure gates docker-radiance), then — when
  # fetchAllModels — the rest of the registry, best-effort, so a switch
  # later needs no download.
  fetchTargets = [ active ] ++ (if cfg.fetchAllModels then
    lib.attrValues (lib.removeAttrs modelRegistry [ cfg.model ])
  else [ ]);

  # Pinned from deploy/compose/seccomp-radiance.json at the image's tag
  # on the upstream forge (see the Upstream-moved note in the header):
  # Docker's default profile refuses io_uring (n-gram table reads) and
  # mbind/set_mempolicy (ROCm host-memory NUMA binding). The 2.12.0
  # and 2.13.0 profiles are byte-identical (same sha256), so the pin
  # is unchanged from the codeberg.org era.
  imageTag = "2.13.0";
  seccompProfile = pkgs.fetchurl {
    url = "https://git.radiance.stilldeadco.de/radiance/radiance-ro/raw/tag/v${imageTag}/deploy/compose/seccomp-radiance.json";
    sha256 = "1kxzl9jsywd2jj09cc5bs9xm2x81cq1kbw4lmp6z713qi4mmxm7j";
  };
  radianceYaml = pkgs.writeText "radiance.yaml" (lib.generators.toYAML { } {
    server = {
      host = "0.0.0.0";
      port = 8000;
    };
    models.${active.servedName} = {
      # The container mounts /var/lib/radiance/models read-only at /models.
      model = "/models/${active.file}";
    } // active.settings;
  });
in
{
  options.services.radiance = {
    enable = lib.mkEnableOption "Radiance inference server (model registry on the R9700)";

    model = lib.mkOption {
      type = lib.types.enum (builtins.attrNames modelRegistry);
      default = "qwen4";
      description = ''
        Which .rad container the radiance server serves. The R9700's
        32 GiB cannot hold two at once, so exactly one model is live per
        boot; switching restarts docker-radiance (and drops live
        sessions). See the registry and sizing math at the top of this
        module.
      '';
    };

    fetchAllModels = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Also download the other registry containers best-effort (a
        failure there never gates docker-radiance), so switching
        services.radiance.model later needs no download wait.
      '';
    };
  };

  config = lib.mkIf config.services.radiance.enable {
    virtualisation.docker.enable = true;
    virtualisation.oci-containers.backend = "docker";

    # Idempotent, resumable fetch of the .rad containers with sha256
    # verification against the repo's published SHA256SUMS. A .verified
    # stamp (sha + size + mtime) skips re-hashing an unchanged file: the
    # boot-time full hash was ~4 minutes (cold ARC read of the whole
    # container) gating docker-radiance — and the pi agent's engine —
    # behind it; the stamp collapses that window to the VRAM load.
    systemd.services.radiance-model-fetch = {
      description = "Radiance — fetch/verify ${active.label} .rad container";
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
        ${pkgs.coreutils}/bin/mkdir -p "$dir"

        # ensure_model FILE SHA256 URL — stamp fast path, full-hash
        # fallback, resumable download with checksum verification. Only
        # deliberate in-place forgery that preserves both size and mtime
        # slips past the stamp — accidental bit-rot is ZFS's own
        # checksumming's job.
        ensure_model() {
          ens_file="$dir/$1"
          ens_expected="$2"
          ens_url="$3"
          ens_stamp="''${ens_file%.rad}.verified"
          if [ -f "$ens_file" ] && [ -f "$ens_stamp" ]; then
            read -r ens_got ens_size ens_mtime < "$ens_stamp" || ens_got=""
            if [ "$ens_got" = "$ens_expected" ] \
                && [ "$ens_size" = "$(${pkgs.coreutils}/bin/stat -c %s "$ens_file")" ] \
                && [ "$ens_mtime" = "$(${pkgs.coreutils}/bin/stat -c %Y "$ens_file")" ]; then
              echo "model $(basename "$ens_file") present, stamp verified (sha256 $ens_got, size/mtime unchanged)"
              return 0
            fi
          fi
          if [ -f "$ens_file" ] && [ "$(${pkgs.coreutils}/bin/sha256sum "$ens_file" | cut -d' ' -f1)" = "$ens_expected" ]; then
            echo "model $(basename "$ens_file") present, sha256 verified"
          else
            ${pkgs.curl}/bin/curl -fL -C - --retry 8 --retry-delay 10 \
              -o "$ens_file" "$ens_url"
            echo "$ens_expected  $ens_file" | ${pkgs.coreutils}/bin/sha256sum -c -
          fi
          printf '%s %s %s\n' "$ens_expected" \
            "$(${pkgs.coreutils}/bin/stat -c %s "$ens_file")" \
            "$(${pkgs.coreutils}/bin/stat -c %Y "$ens_file")" > "$ens_stamp"
        }

        # Selected model: a failure here fails the unit, which holds
        # docker-radiance in `requires` — the server must not start into
        # a model-not-found restart loop.
        echo "--- selected: ${active.servedName}"
        ensure_model "${active.file}" "${active.sha256}" "${active.url}"
        ${lib.concatMapStringsSep "\n" (m: ''
          # Pre-fetch (best-effort): never gates docker-radiance.
          echo "--- prefetch: ${m.servedName}"
          ensure_model "${m.file}" "${m.sha256}" "${m.url}" \
            || echo "WARNING: prefetch of ${m.file} failed; it will be fetched when selected" >&2
        '') (lib.tail fetchTargets)}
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
      image = "stilldeadcode/radiance:${imageTag}";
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