{
  description = "Chris' Jawns";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11"; 
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixpkgs-2411.url = "github:NixOS/nixpkgs/nixos-24.11";
    nixpkgs-2511.url = "github:NixOS/nixpkgs/nixos-25.11";
    nixos-hardware.url = "github:NixOS/nixos-hardware";
    # 26.11 discontinues the nixexprs.tar.xz channel tarball (after
    # 2027-12-31, with Nixpkgs 27.05); following the main nixpkgs input
    # drops that tar.xz lock node entirely instead.
    nixos-hardware.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager/release-26.11"; # unstable until release-26.11 branch exists
    # musnix.url = "github:musnix/musnix";
    # musnix.inputs.nixpkgs.follows = "nixpkgs";
    #nixtheplanet.url = "github:matthewcroughan/NixThePlanet";
    agenix.url = "github:ryantm/agenix";
    agenix.inputs.nixpkgs.follows = "nixpkgs";
    nixos-generators.url = "github:nix-community/nixos-generators";
    nixos-generators.inputs.nixpkgs.follows = "nixpkgs";
    mailserver.url = "gitlab:simple-nixos-mailserver/nixos-mailserver/nixos-26.11";
    nixpkgs-py36.url = "github:NixOS/nixpkgs/407f8825b321617a38b86a4d9be11fd76d513da2";
    nixpkgs-py37.url = "github:NixOS/nixpkgs/79b3d4bcae8c7007c9fd51c279a8a67acfa73a2a";
    nixpkgs-py39.url = "github:NixOS/nixpkgs/fe7ab74a86d78ba00d144aa7a8da8c71a200c563";
    # git rev-list -1 --before="2025-06-20 00:00" nixos-25.05
    nixpkgs-signal-7561.url = "github:NixOS/nixpkgs/6d1ec64b8381b62f7aeb754523fda3706e687210";
    nixpkgs-fix-protonvpn.url = "github:mcdonc/nixpkgs/fix-protonvpn";
    # locked nixpkgs master with claude-code 2.1.92 (2.1.88 yanked from npm)
    nixpkgs-claude-code.url = "github:NixOS/nixpkgs/20e346320f6e089ab8621328d0399579d1dd3bff";
    # locked revision of nixos-25.11 as of 2026-03-13, prevent recompiles below
    nixpkgs-pjsip.url = "github:NixOS/nixpkgs/3e20095fe3c6cbb1ddcef89b26969a69a1570776";
    # locked revision of nixos-25.11 as of 2026-03-21, prevent emacs recompiles
    nixpkgs-emacs.url = "github:NixOS/nixpkgs/fea3b367d61c1a6592bc47c72f40a9f3e6a53e96";
    herdr.url = "github:ogulcancelik/herdr/v0.6.2";
    herdr.inputs.nixpkgs.follows = "nixpkgs";
    microvm.url = "github:microvm-nix/microvm.nix";
    microvm.inputs.nixpkgs.follows = "nixpkgs";
    # nixpkgs-olive.url =
    #   "github:NixOS/nixpkgs/0aca8f43c8dba4a77aa0c16fb0130237c3da514c";
    patchmill.url = "github:mcdonc/patchmill/i455-run-once-sh";
    # msks workspace-microvm daemon + host client (hosts/roles/msks.nix).
    # No nixpkgs follows: the flake's own pin builds the wheel.
    msks.url = "github:mcdonc/msks";
    # inferguild guildhall engine + NixOS module (arctor role).
    # No nixpkgs follows: the module's default package builds the Go
    # source through the consumer's nixpkgs.
    inferguild.url = "github:mcdonc/inferguild";
  };

  outputs =
    inputs:
    let

      my_overlay = (
        self: super:
        {
          # NVENC in OBS: patches the obs-nvenc test executable with the
          # NVIDIA driver runpath so it can dlopen libnvidia-encode
          obs-studio = super.obs-studio.override { cudaSupport = true; };

          # DaVinci Resolve on keithmoon's R9700 (amdgpu/RDNA4): two things.
          #
          # (1) bake the Rusticl OpenCL env into the FHS sandbox so every
          # launch path gets it. A desktop-entry-only env is bypassed by the
          # KDE taskbar pin, which launches the *package's*
          # davinci-resolve-studio.desktop with a plain exec — Resolve then
          # sees no OpenCL GPU ("Unsupported GPU Processing Mode").
          # RUSTICL_ENABLE is inert on hosts without mesa.opencl (the NVIDIA
          # machines); QT_QPA_PLATFORM=xcb is the wiki recommendation
          # (Resolve can't run native Wayland, nixpkgs#341634);
          # PULSE_LATENCY_MSEC is the alsa-pulse workaround from
          # roles/davinci-resolve/alsa-pulse.nix.
          #
          # (2) GPU video encoding: stock Resolve on Linux only hardware
          # encodes via NVENC. EdvinNilsson/ffmpeg_encoder_plugin adds
          # ffmpeg encoders (x264/x265/SVT-AV1 CPU + VAAPI/Vulkan/NVENC GPU)
          # to the Deliver tab — the VAAPI ones ride the R9700's VCN block
          # via Mesa (h264/hevc/av1 vaapi encode verified on this box).
          # Encoder plugins are Studio-only and load from
          # <resolve-root>/IOPlugins/, so rebuild the inner resolve app
          # (passthru.davinci) with the plugin installed and point the
          # sandbox's runScript + license/Extras binds at the patched root
          # (upstream embeds the original root in those three places —
          # re-deriving only them keeps the rest of the FHS env
          # upstream-owned, so nixpkgs version bumps flow through).
          # Refs: discourse.nixos.org/t/37699/73 (proven NixOS recipe),
          # https://github.com/EdvinNilsson/ffmpeg_encoder_plugin
          davinci-resolve-studio =
            let
              base = super.davinci-resolve-studio;
              resolve-app = base.passthru.davinci;
              ffmpeg-encoder-plugin =
                self.callPackage ./pkgs/davinci-ffmpeg-encoder-plugin
                  { };
              resolve-app-patched = resolve-app.overrideAttrs (old: {
                # .license/Extras placeholders already come from upstream's
                # installPhase; IOPlugins is the addition.
                postInstall = (old.postInstall or "") + ''
                  mkdir -p $out/IOPlugins/ffmpeg_encoder_plugin.dvcp.bundle/Contents/Linux-x86-64
                  cp ${ffmpeg-encoder-plugin}/IOPlugins/ffmpeg_encoder_plugin.dvcp.bundle/Contents/Linux-x86-64/ffmpeg_encoder_plugin.dvcp \
                    $out/IOPlugins/ffmpeg_encoder_plugin.dvcp.bundle/Contents/Linux-x86-64/
                '';
              });
            in
            base.override {
              buildFHSEnv = args:
                super.buildFHSEnv (args // {
                  # Mirrors upstream's runScript (QT env, LD_LIBRARY_PATH,
                  # "args win over resolve" for the subtool wrappers) with
                  # the patched root swapped in. Update alongside
                  # pkgs/by-name/da/davinci-resolve if upstream grows env
                  # exports here.
                  #
                  # openapv comes BEFORE ${resolve-app-patched}/libs on
                  # purpose: resolve bundles an ancient liboapv.so.1 (0.1)
                  # in libs/, and the ffmpeg encoder plugin's libavcodec
                  # (nixpkgs ffmpeg 9) needs the openapv 1.1.2 symbols
                  # (oapvm_write_mdcv/cll) — with the bundled one first,
                  # dlopening the plugin fails with "undefined symbol:
                  # oapvm_write_mdcv". openapv 1.1.2.0 exports all 11
                  # oapv symbols resolve's own binary imports, so resolve
                  # itself is unaffected by the swap.
                  runScript =
                    "${super.bash}/bin/bash ${super.writeText "davinci-wrapper" ''
                      export QT_XKB_CONFIG_ROOT="${super.xkeyboard_config}/share/X11/xkb"
                      export QT_PLUGIN_PATH="${resolve-app-patched}/libs/plugins:$QT_PLUGIN_PATH"
                      export LD_LIBRARY_PATH=$LD_LIBRARY_PATH:/usr/lib:/usr/lib32:${super.openapv}/lib:${resolve-app-patched}/libs
                      if [ $# -gt 0 ]; then exec "$@"; else exec ${resolve-app-patched}/bin/resolve; fi
                    ''}";
                  extraBwrapArgs = (args.extraBwrapArgs or [ ]) ++ [
                    "--setenv" "RUSTICL_ENABLE" "radeonsi"
                    "--setenv" "QT_QPA_PLATFORM" "xcb"
                    "--setenv" "PULSE_LATENCY_MSEC" "60"
                    ''--bind "$HOME"/.local/share/DaVinciResolve/license ${resolve-app-patched}/.license''
                    ''--bind "$HOME"/.local/share/DaVinciResolve/Extras ${resolve-app-patched}/Extras''
                  ];
                });
            };

          # XXX26.11 the branch tip ships postfix-tlspol 1.17.1, whose go.mod
          # requires go >= 1.27.5, but 26.11's go is 1.27.4 — the package fails
          # to build and takes the whole system switch down with it. unstable
          # pairs a buildable postfix-tlspol (1.16.0) with go 1.27.5. Pull it
          # from there until 26.11 bumps go, then drop this line.
          postfix-tlspol =
            inputs.nixpkgs-unstable.legacyPackages.${super.stdenv.hostPlatform.system}.postfix-tlspol;

          # XXX26.11 newer meson removed the build-dir fallback for
          # install_data sources; upstream's pinned meson.build installs the
          # *generated* manifest.ttl via a bogus 'build/manifest.ttl' relative
          # path (nixpkgs unfixed as of d4f25a3e). Install it via
          # configure_file instead.
          speech-denoiser = super.speech-denoiser.overrideAttrs (old: {
            postPatch = (old.postPatch or "") + ''
              substituteInPlace meson.build \
                --replace "configuration : manifest_conf)" "configuration : manifest_conf, install : true, install_dir : install_folder)" \
                --replace "install_data(['build/manifest.ttl', 'lv2ttl/sdenoise.ttl'],install_dir : install_folder)" "install_data(['lv2ttl/sdenoise.ttl'],install_dir : install_folder)"
            '';
          });

          # XXX26.11 python3xxPackages.lgpio fails to build: lgpio's SWIG
          # interface (PY_LGPIO/lgpio.i) uses the Python 2 C API
          # (PyInt_*/PyString_*). Older SWIG emitted py2->py3 compat
          # defines into the generated wrapper; swig 4.5.1 in 26.11
          # doesn't, and GCC 16 makes the implicit function declarations
          # and int-to-pointer conversions hard errors (nixpkgs unfixed
          # as of 26.11.20261213.93e159b, affects the doorserver
          # breakonthru pyenv). Rewrite the typemaps to the Python 3 C
          # API before swig regenerates lgpio_wrap.c.
          pythonPackagesExtensions = super.pythonPackagesExtensions ++ [
            (py-final: py-prev: {
              lgpio = py-prev.lgpio.overrideAttrs (old: {
                postPatch = (old.postPatch or "") + ''
                  substituteInPlace PY_LGPIO/lgpio.i \
                    --replace-fail PyInt_Check PyLong_Check \
                    --replace-fail PyInt_AsLong PyLong_AsLong \
                    --replace-fail PyInt_FromLong PyLong_FromLong \
                    --replace-fail PyString_FromString PyUnicode_FromString
                '';
              });
            })
          ];
        }
      );

      mkSystem =
        host:
        let
          shared-mods = [
            (
              # locally-used options for my jawns
              { lib, ... }:
              {
                options.jawns = {
                  isworkstation = lib.mkOption {
                    type = lib.types.bool;
                    description = "Is this build for a graphical workstation?";
                    default = lib.mkDefault false;
                  };
                };
              }
            )
            inputs.home-manager.nixosModules.home-manager
            inputs.agenix.nixosModules.default
            #inputs.nixtheplanet.nixosModules.macos-ventura
            #inputs.musnix.nixosModules.musnix
            (
              { config, pkgs, ... }:
              {
                nixpkgs.overlays = [ my_overlay ];
              }
            )
            {
              home-manager = {
                useUserPackages = true;
                extraSpecialArgs = specialArgs;
              };
            }
            (
              { lib, ... }:
              {
                # Workaround for nixpkgs#607229: python 3.14.11's Doc build sets
                # html_search_scorer to a path Sphinx resolves against the CWD
                # instead of the conf dir, so python3.14-doc fails with
                # FileNotFoundError: tools/static/search_scorer.js. Because
                # documentation.doc.enable installs every package's "doc" output
                # into the system path, that one broken output halts every host's
                # system build. The upstream fix (sphinx#15026, nixpkgs#607264)
                # hasn't landed in this nixpkgs yet. mkDefault so any host can
                # re-enable docs; drop this whole block once nixpkgs ships the
                # sphinx fix. (While off: no NixOS HTML manual/nixos-help and no
                # per-package /share/doc; man/info pages are unaffected.)
                documentation.doc.enable = lib.mkDefault false;
              }
            )
          ];
          forkInputs = with inputs; [
            {
              name = "pkgs-unstable";
              value = nixpkgs-unstable;
            }
            {
              name = "pkgs-2411";
              value = nixpkgs-2411;
            }
            {
              name = "pkgs-2511";
              value = nixpkgs-2511;
            }
            # {
            #   name = "pkgs-olive";
            #   value = nixpkgs-olive;
            # }
            {
              name = "pkgs-py36";
              value = nixpkgs-py36;
            }
            {
              name = "pkgs-py37";
              value = nixpkgs-py37;
            }
            {
              name = "pkgs-py39";
              value = nixpkgs-py39;
            }
            {
              name = "pkgs-signal-7561";
              value = nixpkgs-signal-7561;
            }
            {
              name = "pkgs-fix-protonvpn";
              value = nixpkgs-fix-protonvpn;
            }
            {
              name = "pkgs-pjsip";
              value = nixpkgs-pjsip;
            }
            {
              name = "pkgs-claude-code";
              value = nixpkgs-claude-code;
            }
            {
              name = "pkgs-emacs";
              value = nixpkgs-emacs;
            }
          ];
          mkNpFork = forkinput: {
            name = forkinput.name;
            value = import forkinput.value {
              system = host.system;
              config.allowUnfree = true;
              overlays = forkinput.overlays or [ ];
            };
          };
          forks = builtins.listToAttrs ((builtins.map (i: mkNpFork i)) forkInputs);
          specialArgs =
            inputs
            // forks
            // {
              inherit inputs;
            };

        in
        {
          name = host.hostname;
          value = inputs.nixpkgs.lib.nixosSystem {
            inherit specialArgs;
            modules = shared-mods ++ [
              { nixpkgs.hostPlatform.system = host.system; }
              (./. + "/hosts/${host.hostname}.nix")
            ];
          };
        };

      hosts = [
        {
          hostname = "thinknix50";
          system = "x86_64-linux";
        }
        {
          hostname = "thinknix51";
          system = "x86_64-linux";
        }
        {
          hostname = "thinknix512";
          system = "x86_64-linux";
        }
        {
          hostname = "thinknix52";
          system = "x86_64-linux";
        }
        {
          hostname = "thinkcentre1";
          system = "x86_64-linux";
        }
        {
          hostname = "optinix";
          system = "x86_64-linux";
        }
        {
          hostname = "nixcentre";
          system = "x86_64-linux";
        }
        {
          hostname = "nixos-vm";
          system = "x86_64-linux";
        }
        {
          hostname = "keithmoon";
          system = "x86_64-linux";
        }
        {
          hostname = "klangk-ci";
          system = "x86_64-linux";
        }
        {
          hostname = "klangk-jit";
          system = "x86_64-linux";
        }
        {
          hostname = "klangk-jit-ctr";
          system = "x86_64-linux";
        }
        {
          hostname = "klangk-jit52";
          system = "x86_64-linux";
        }
        {
          hostname = "arctor";
          system = "x86_64-linux";
        }
        {
          hostname = "dodemo";
          system = "x86_64-linux";
        }
        {
          hostname = "lock802";
          system = "aarch64-linux";
        }
        {
          hostname = "clonelock802";
          system = "aarch64-linux";
        }
      ];
      configs = builtins.listToAttrs ((builtins.map (h: mkSystem h)) hosts);
    in
    {
      nixosConfigurations = configs;
      # Expose host architectures for scripts to query
      hostArchitectures = builtins.listToAttrs (
        builtins.map (h: {
          name = h.hostname;
          value = h.system;
        }) hosts
      );
    };
}
