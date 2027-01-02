{
  config,
  pkgs,
  lib,
  nixos-hardware,
  inputs,
  options,
  ...
}:

{
  imports = [
    ../users/chrism
    ./roles/workstation.nix
    ./roles/inferguild-auth.nix
    ./roles/intel.nix
    "${nixos-hardware}/common/pc/ssd"
    ./roles/encryptedzfs.nix
    ./roles/dns/resolved-tls.nix
    ./roles/davinci-resolve/studio.nix
    ./roles/steam.nix
    ./roles/speedtest
    ./roles/gitea.nix
    ./roles/pocket-id.nix
    ./roles/pocket-id-sso.nix
    ./roles/strata.nix
    ./roles/idracfanctl.nix
    #./roles/tailscale
    #./roles/rc505
    #./roles/ollama.nix
    ./roles/mailrelayer.nix
    ./roles/zedalerts.nix
    ./roles/journalwatch.nix
    ./roles/gh-jit-pool.nix
    ./roles/msks-prefetch.nix
    ./roles/gh-jit-pool-sudo.nix
    #./roles/nvidiapassthru.nix # R9700 swap 2026-12-20: NVIDIA-only (cudatoolkit, nvidia-container-toolkit); soliplex container GPU lanes need a ROCm (/dev/kfd + /dev/dri) rethink
    ./roles/dictation.nix
    ./roles/msks.nix
    ./roles/llamacpp.nix
    ./roles/radiance.nix
    # XXX upstream renamed the beadle module/option/unit to "guild":
    inputs.inferguild.nixosModules.guild
    #./roles/vllm.nix

    ./roles/sudorelax.nix

    # microvm.nix host module: declares microvm.vms below as systemd units
    # (microvm@<name>.service) with state under /var/lib/microvms/<name>/.
    inputs.microvm.nixosModules.host
  ];

  # TEMPORARILY OFF: oauth2-proxy crash-loops while tailscaled is logged
  # out (keithmoon fell off the tailnet — node key expiry — so MagicDNS
  # is gone and OIDC discovery of https://keithmoon.tail33f8f4.ts.net
  # NXDOMAINs at startup). Every `nixos-rebuild switch` reports the
  # failed unit and exits 4 even though the switch itself applies. The
  # rest of roles/pocket-id-sso.nix stays in place; nginx's /oauth2/*
  # locations will 502 and the :9443 gate won't authenticate until this
  # is reverted. Re-enable after `sudo tailscale login` rejoins the
  # tailnet: remove this override, `nixos-rebuild switch`, then
  #   systemctl reset-failed pocket-id-sso-configure oauth2-proxy
  #   systemctl restart pocket-id-sso-configure oauth2-proxy
  services.oauth2-proxy.enable = lib.mkForce false;
  # Drop the unit file entirely too: with enable=false the role's
  # after/requires fragment would otherwise emit a unit with no ExecStart,
  # which systemd refuses to load ("bad unit file setting" — and the
  # switch still tries to start it, keeping the exit-4 alive).
  systemd.services.oauth2-proxy.enable = false;

  system.stateVersion = "24.05";

  # Podman: enable the NixOS module (provides policy.json, subuid/subgid, etc.)
  # Storage on ext4 — ZFS lacks idmapped mount support, causing
  # storage-chown-by-maps to hang with --userns=keep-id.
  virtualisation.podman.enable = true;
  # XXX26.11 storage.settings split into rootful/rootless (the old unified
  # option now applies to both and "will likely not work as intended")
  virtualisation.containers.storage.rootful.settings.storage = {
    driver = "overlay";
    graphroot = "/steam2/podman/storage";
    runroot = "/steam2/podman/run";
  };
  virtualisation.containers.storage.rootless.settings.storage = {
    driver = "overlay";
    graphroot = "/steam2/podman/storage";
    runroot = "/steam2/podman/run";
  };

  # environment.extraInit =
  #   let
  #     cachix-file = config.age.secrets."mcdonc-unhappy-cachix-authtoken".path;
  #   in
  #   ''
  #     export CACHIX_AUTH_TOKEN=$(cat "${cachix-file}"|xargs)
  #   '';

  services.tailscale.enable = true;

  # services.ollama.host = "0.0.0.0";
  # services.open-webui.host = "0.0.0.0";

  services.idracfanctl.enable = true;
  services.idracfanctl.fan-percent-min = 15;
  services.idracfanctl.fan-percent-max = 65;
  services.idracfanctl.temp-cpu-min = 43;
  services.idracfanctl.temp-cpu-max = 96;

  # inferguild guild (formerly "beadle"): this machine serves idle GPU
  # hours to the guild. Attach-only (#110): it meters the Radiance
  # server the radiance role runs on this box (Qwen4-35B-A3B IQ4R-v4
  # + DFlash2, port 8000; the R9700's 21.7 GiB weights leave ~9-11GB
  # for the Wayland desktop — the sizing math is in roles/radiance.nix)
  # — it never spawns or updates an engine. The node linked via the
  # device flow back when it metered llama-server; node.json persists
  # in the state dir, so the swap is config-only. The catalog key pins
  # the guild's public half straight from the flake input; the model
  # declares the rad container its engine loads (#89), so the daemon
  # hashes the signed set in place. Blessed 2026-12-21: tier t4 (the
  # founder override — the draft's bytes-derived t5 over-classes
  # because the file carries the host-RAM PLE table; VRAM residency
  # is ~22 GiB), price 4:8, reasoning hint 1024. Context walked
  # 32K -> 64K -> 128K -> 262144 with the engine (catalog v5,
  # inferguild #199/#198) after the desktop agent's mid-thinking
  # truncations; the claim must exactly match the signed entry at
  # every rebuild.
  # The engine is
  # keyless until #153 (the daemon cannot speak an engine API key).
  services.guild = {
    enable = true;
    # #249: the module mints no service account and owns no state-dir
    # mode. The daemon runs as chrism, on the state dir attach created
    # in chrism's home (node.json, 0600, lives beside catalog.json and
    # guild.sock); chrism must be able to read node.json and write the
    # dir — both hold by attaching as chrism.
    user = "chrism";
    identityFile = "/home/chrism/.local/state/guild/node.json";
    guildhallUrl = "https://hall.inferguild.org";
    catalogKeyFile = "${inputs.inferguild}/keys/guild-engine-signing.pub";
    engineUrl = "http://127.0.0.1:8000";
    engineIdentity = "radiance";
    # inferguild #382: Radiance speaks no /slots, so parallel is the
    # whole advertisement. Its running concurrency is max-num-seqs: 2
    # (roles/radiance.nix). Two, not the 16-request acceptance cap:
    # the ad is a KV-cache proxy, and only running sessions hold KV.
    parallel = 2;
    models = [
      {
        id = "qwen4-35b-a3b-iq4r-v4-df2";
        container = "rad";
        path = "/var/lib/radiance/models";
        quant = "IQ4R-v4";
        context = 262144;
      }
    ];
  };

  #services.nix-serve.enable = true;
  #services.nix-serve.secretKeyFile = "/nix-serve-private";

  networking.hostId = "90ca4330";
  networking.hostName = "keithmoon";

  # SAME-SITE AUTH-FETCH TEST MODE (reversible — comment out + rebuild
  # to remove): the klangkd dev UI answers at
  # https://klangkd.tail33f8f4.ts.net:8997 via loopback, so its origin
  # shares a registrable domain with the oauth2-proxy gates
  # (*.tail33f8f4.ts.net is one site; ts.net is a public suffix) —
  # popup-login cookies then ride the tab's same-site fetches.
  networking.hosts = {
    "127.0.0.1" = [ "klangkd.tail33f8f4.ts.net" ];
  };

  boot.initrd.availableKernelModules = [
    "ahci"
    "xhci_pci"
    "ehci_pci"
    "megaraid_sas"
    "usb_storage"
    "usbhid"
    "sd_mod"
    # R9700 (RDNA4) swap 2026-12-20: early KMS — high-res console and a
    # smooth handoff to kwin_wayland.
    "amdgpu"
  ];
  # see prepserver.sh
  boot.initrd.secrets."/key.txt" = /key.txt;
  boot.extraModulePackages = [ ];

  # dont ask for "d/o" credentials
  boot.zfs.requestEncryptionCredentials = lib.mkForce [ "NIXROOT" ];

  fileSystems."/nix" = {
    device = "NIXROOT/nix";
    fsType = "zfs";
  };

  fileSystems."/steam1" = {
    device = "/dev/disk/by-id/ata-Samsung_SSD_850_EVO_1TB_S21CNXAG612853H";
    fsType = "ext4";
  };

#  fileSystems."/steam2" = {
#    device = "/dev/disk/by-id/ata-Samsung_SSD_850_EVO_1TB_S21CNXAG619917K";
#    fsType = "ext4";
#  };

  # # use the VFlash SD card to boot
  # fileSystems."/boot" = lib.mkForce
  #   {
  #     device = "/dev/disk/by-id/usb-iDRAC_VFBOOT_20120731-2-0:0-part1";
  #     fsType = "vfat";
  #   };

  # use the double SD card to boot
  fileSystems."/boot" = lib.mkForce {
    device = "/dev/disk/by-id/usb-DELL_IDSDM_012345678901-0:0";
    fsType = "vfat";
  };

  # note that this is chowned in activationScripts
  boot.zfs.extraPools = [ "d" ];

  # don't run updatedb on these disks
  services.locate.prunePaths = [
    "/d"
    "/steam1"
    "/steam2"
  ];

  # 20 GiB max ARC cache
  boot.kernelParams = [
    "zfs.zfs_arc_max=21474836480"
    # R9700 (RDNA4) swap 2026-12-20: dropped nvidia-drm.modeset=1 — it was
    # the XXX26.11 kwin_wayland-on-NVIDIA workaround; amdgpu modesets by
    # default.
  ];

  # Enable OpenGL (userspace GL/Vulkan — RADV/RadeonSI serve the R9700)
  hardware.graphics.enable = true;

  # nixos-hardware's common/cpu/intel also imports common/gpu/intel, which
  # (because allowUnfree is true) adds the full Intel iGPU stack — including
  # intel-ocl — to hardware.graphics.extraPackages. intel-ocl's only source
  # (Intel's SRB5.0_linux64.zip) is gone: registrationcenter-download.intel.com
  # returns 403 and web.archive.org rate-limits with 429, so the fetch fails
  # and takes the whole system build down with it. keithmoon has no Intel iGPU
  # (Xeon E5-2697 v4 + R9700 only), so none of this stack is used. Selecting
  # the media driver flips useIntelVaapiDriver off, which drops intel-ocl and
  # the legacy intel-vaapi-driver from the list; the cached intel-media-driver /
  # intel-compute-runtime / vpl-gpu-rt remain and are harmless.
  hardware.intelgpu.vaapiDriver = "intel-media-driver";

  # Workaround for nixpkgs#607229: python 3.14.11's Doc build sets
  # html_search_scorer to a path that Sphinx resolves against the CWD instead
  # of the conf dir, so python3.14-doc dies with
  # FileNotFoundError: tools/static/search_scorer.js. Because
  # documentation.doc.enable installs every package's "doc" output into the
  # system path, that one broken output stops the whole system build. The
  # upstream fix (sphinx#15026, nixpkgs#607264) has not landed in this nixpkgs
  # yet. Turning off "doc"-output installation skips the broken python docs;
  # man/info pages are separate options and keep working. Re-enable once
  # nixpkgs ships the sphinx fix. (Side effect while off: no NixOS HTML manual
  # / nixos-help and no per-package /share/doc.)
  documentation.doc.enable = false;

  # R9700 (RDNA4) swap 2026-12-20: amdgpu replaces the nvidia stack —
  # videoDrivers, the Coolbits fan hack and the whole hardware.nvidia block
  # are gone. Chassis fan floor/ceiling stays on idracfanctl (iDRAC-side,
  # GPU-agnostic); the card's own fan is kernel-managed.
  services.xserver.videoDrivers = [ "amdgpu" ];

  # services.samba = {
  #   enable = true;
  #   openFirewall = true;
  #   settings = {
  #     global = {
  #       workgroup = "WORKGROUP";
  #       "server string" = "keithmoon";
  #       "netbios name" = "keithmoon";
  #       security = "user";
  #       browseable = "yes";
  #       "smb encrypt" = "required";
  #       # note: localhost is the ipv6 localhost ::1
  #       "hosts allow" = "192.168.1. 127.0.0.1 localhost";
  #       "hosts deny" = "0.0.0.0/0";
  #       "guest account" = "nobody";
  #       "map to guest" = "bad user";
  #       "log level" = "nmbd:0";
  #     };
  #     root = {
  #       path = "/";
  #       browseable = "yes";
  #       writeable = "yes";
  #       "read only" = "no";
  #       "guest ok" = "no";
  #       "create mask" = "0644";
  #       "directory mask" = "0755";
  #       "force user" = "chrism";
  #       "force group" = "users";
  #     };
  #     v = {
  #       path = "/home/chrism/v";
  #       browseable = "yes";
  #       writeable = "yes";
  #       "read only" = "no";
  #       "guest ok" = "no";
  #       "create mask" = "0644";
  #       "directory mask" = "0755";
  #       "force user" = "chrism";
  #       "force group" = "users";
  #     };
  #     homes = {
  #       browseable = "no";
  #       # note: each home will be browseable; the "homes" share will not.
  #       "read only" = "no";
  #       "guest ok" = "no";
  #       "create mask" = "0644";
  #       "directory mask" = "0755";
  #     };
  #   };
  # };

  # # filter out stupid samba nmdb messages from log (doesnt seem to work)
  # systemd.services.samba-nmbd.serviceConfig = {
  #   StandardOutput = "null";
  #   StandardError = "null";
  # };

  # none of this seems to be necessary 7/13/2025.
  #
  # services.avahi = {
  #   # systemd-resolved now handles mDNS publishing except services.  That's why
  #   # publish.enable is false but publish.userServices is true.  Keep an eye
  #   # on systemd.dnssd (service publishing) to totally replace avahi.
  #   enable = true;
  #   #publish.enable = true;
  #   publish.userServices = true;
  #   # ^^ Needed to allow samba to automatically register mDNS records
  #   # without the need for an `extraServiceFile`
  #   nssmdns4 = true;
  #   openFirewall = true;
  # };

  # avahi config is required for samba to work (maybe?  untested)

  # services.samba-wsdd = {
  #   enable = true;
  #   openFirewall = true;
  # };

  # --- msks deployment host (#229, #231)
  # --- msks dev mode (#231): the capability wrapper the devenv msksd
  # process execs — setpriv carrying the two ambient caps the
  # daemon's egress stack needs (per-VM taps, nftables/NFQUEUE,
  # DHCP 67, DNS 53). The whole grant: root-owned in /run/wrappers,
  # usable only as
  #   msks-caps --inh-caps=+net_admin,+net_bind_service \
  #     --ambient-caps=+net_admin,+net_bind_service -- <cmd>
  # (both flags required: ambient needs the caps inheritable first,
  # and file caps alone never reach exec'd children). The wrapper
  # path is store-free and stable, unlike devenv's capability broker
  # whose root helper rides a rotating store path and wildcard
  # sudoers — tried and rejected as more machinery for the same
  # grant.
  security.wrappers.msks-caps = {
    source = "${pkgs.util-linux}/bin/setpriv";
    capabilities = "cap_net_admin,cap_net_bind_service+ep";
    owner = "root";
    group = "users";
    permissions = "u+rx,g+rx";
  };

  # --- microvm.nix trial VMs (msks research)
  # Two fully-declarative MicroVMs, started manually:
  #   systemctl start microvm@vm-a   (then: ssh -p 2222 root@127.0.0.1, pw: demo123)
  #   systemctl start microvm@vm-b   (then: ssh -p 2223 root@127.0.0.1, pw: demo123)
  # Stop with systemctl stop microvm@vm-a (graceful shutdown via microvm-shutdown).
  # Boot log: journalctl -u microvm@vm-a
  #
  # Hypervisor is qemu here because it alone offers user-mode networking
  # (slirp) — no tap/bridge/host-network changes on this workstation. To try
  # cloud-hypervisor instead, set hypervisor = "cloud-hypervisor" and switch
  # the interface to type = "tap" (needs a bridge; see
  # https://microvm-nix.github.io/microvm.nix/simple-network.html). The
  # virtiofs ro-store share below already exercises the CH-style stack.
  # microvm.vms =
  #   let
  #     guest =
  #       {
  #         name,
  #         hostPort,
  #         mac,
  #       }:
  #       {
  #         config =
  #           { pkgs, ... }:
  #           {
  #             networking.hostName = name;

  #             # Share the host's nix store read-only over virtiofs (no
  #             # squashfs/erofs image build), plus a tmpfs-backed writable
  #             # overlay so the guest can install packages.
  #             microvm.shares = [
  #               {
  #                 proto = "virtiofs";
  #                 tag = "ro-store";
  #                 source = "/nix/store";
  #                 mountPoint = "/nix/.ro-store";
  #               }
  #             ];
  #             microvm.writableStoreOverlay = "/nix/.rw-store";

  #             microvm.hypervisor = "qemu";
  #             microvm.vcpu = 2;
  #             microvm.mem = 1024;

  #             # slirp user networking; hostfwd bound to localhost only, so
  #             # the VMs are reachable from this host but not from the LAN.
  #             microvm.interfaces = [
  #               {
  #                 type = "user";
  #                 id = "vm-${name}";
  #                 inherit mac;
  #               }
  #             ];
  #             microvm.forwardPorts = [
  #               {
  #                 from = "host";
  #                 proto = "tcp";
  #                 host.address = "127.0.0.1";
  #                 host.port = hostPort;
  #                 guest.port = 22;
  #               }
  #             ];

  #             # Persistent /var (image volume under /var/lib/microvms/<name>)
  #             microvm.volumes = [
  #               {
  #                 mountPoint = "/var";
  #                 image = "var.img";
  #                 size = 2048;
  #               }
  #             ];

  #             services.openssh.enable = true;
  #             services.openssh.settings.PermitRootLogin = "yes";
  #             # /etc is ephemeral (read-only root image): persist host keys on
  #             # the /var volume so they survive VM restarts.
  #             services.openssh.hostKeys = [
  #               {
  #                 path = "/var/lib/ssh/ssh_host_ed25519_key";
  #                 type = "ed25519";
  #               }
  #             ];
  #             users.users.root.password = "demo123";

  #             system.stateVersion = "25.11";
  #           };
  #       };
  #   in
  #   {
  #     vm-a = guest {
  #       name = "vm-a";
  #       hostPort = 2222;
  #       mac = "02:00:00:00:0a:01";
  #     };
  #     vm-b = guest {
  #       name = "vm-b";
  #       hostPort = 2223;
  #       mac = "02:00:00:00:0b:01";
  #     };
  #   };

  system.activationScripts.chrism_home_x = pkgs.lib.stringAfter [ "users" ] ''
    chmod o+x /home/chrism
    mkdir -p /home/chrism/v
    chown chrism:users /home/chrism/v
    # mkdir -p /home/chrism/v/postgresql
    # chown postgres:postgres /home/chrism/v/postgresql
    ln -sf /home/chrism/v /v
    chown chrism:users /steam1
    chown chrism:users /steam2
    chown chrism:users /d
    #chown chrism:users /et
  '';

  # services.postgresql = {
  #   package = pkgs.postgresql_15;
  #   enable = true;
  #   enableTCPIP = true;
  #   settings.port = 5432;
  #   dataDir="/v/postgresql/${config.services.postgresql.package.psqlSchema}";
  #   authentication = pkgs.lib.mkForce ''
  #     # TYPE  DATABASE        USER            ADDRESS                 METHOD
  #     local   all             all                                     trust
  #     host    all             all             127.0.0.1/32            trust
  #     host    all             all             192.168.1.0/24          trust
  #   '';
  # initialScript = pkgs.writeText "postgres-init-script" ''
  #   CREATE ROLE resolve WITH LOGIN PASSWORD 'resolve' CREATEDB;
  # '';
  # };

  # resolve "network->connect"
  # name: videos
  # ip:
  # username: resolve
  # pass:

  services.syncoid = {
    enable = true;
    interval = "*:35"; # run this less often than sanoid (every hour at 35 mins)
    #commonArgs = [ "--debug" ];
    commands = {
      "home-keithmoon" = {
        source = "NIXROOT/home";
        target = "d/home-keithmoon";
        sendOptions = "w c";
      };
      "home-optinix" = {
        sshKey = "/var/lib/syncoid/backup.key";
        source = "backup@optinix.local:NIXROOT/home";
        target = "d/home-optinix";
        sendOptions = "w c";
        extraArgs = [ "--sshoption=StrictHostKeyChecking=off" ];
      };
      "home-thinknix52" = {
        sshKey = "/var/lib/syncoid/backup.key";
        source = "backup@thinknix52.local:NIXROOT/home";
        target = "d/home-thinknix52";
        sendOptions = "w c";
        extraArgs = [ "--sshoption=StrictHostKeyChecking=off" ];
      };
      "home-thinknix50" = {
        sshKey = "/var/lib/syncoid/backup.key";
        source = "backup@thinknix50.local:NIXROOT/home";
        target = "d/home-thinknix50";
        sendOptions = "w c";
        extraArgs = [ "--sshoption=StrictHostKeyChecking=off" ];
      };
      "home-thinknix512" = {
        sshKey = "/var/lib/syncoid/backup.key";
        source = "backup@thinknix512.local:NIXROOT/home";
        target = "d/home-thinknix512";
        sendOptions = "w c";
        extraArgs = [ "--sshoption=StrictHostKeyChecking=off" ];
      };
      # sudo zfs allow backup compression,hold,send,snapshot,mount,destroy NIXROOT/home
    };
    localSourceAllow = options.services.syncoid.localSourceAllow.default ++ [
      "mount"
    ];
    localTargetAllow = options.services.syncoid.localTargetAllow.default ++ [
      "destroy"
    ];
  };

  services.sanoid = {
    enable = true;
    #extraArgs = [ "--debug" ];
    interval = "*:2,32"; # run this more often than syncoid (every 30 mins)
    datasets = {
      "NIXROOT/home" = {
        autoprune = true;
        autosnap = true;
        hourly = 1;
        daily = 1;
        weekly = 1;
        monthly = 1;
        yearly = 0;
      };
      "d/o" = {
        autoprune = true;
        autosnap = true;
        hourly = 0;
        daily = 0;
        weekly = 2;
        monthly = 0;
        yearly = 0;
      };
      # https://github.com/jimsalterjrs/sanoid/wiki/Syncoid#snapshot-management-with-sanoid
      "d/home-keithmoon" = {
        autoprune = true;
        autosnap = false;
        hourly = 4;
        daily = 7;
        weekly = 4;
        monthly = 12;
        yearly = 0;
      };
      "d/home-optinix" = {
        autoprune = true;
        autosnap = false;
        hourly = 4;
        daily = 7;
        weekly = 4;
        monthly = 12;
        yearly = 0;
      };
      "d/home-thinknix52" = {
        autoprune = true;
        autosnap = false;
        hourly = 4;
        daily = 7;
        weekly = 4;
        monthly = 12;
        yearly = 0;
      };
      "d/home-thinknix50" = {
        autoprune = true;
        autosnap = false;
        hourly = 4;
        daily = 7;
        weekly = 4;
        monthly = 12;
        yearly = 0;
      };
      "d/home-thinknix512" = {
        autoprune = true;
        autosnap = false;
        hourly = 4;
        daily = 7;
        weekly = 4;
        monthly = 12;
        yearly = 0;
      };
    };
  };

  # Loopback btrfs volume on ext4 (avoids ZFS double-CoW).
  # Image lives on /steam2; mounted at /steam2/btrfs.
  systemd.services.btrfs-loopback = {
    description = "Mount btrfs loopback image";
    after = [ "local-fs.target" ];
    wantedBy = [ "multi-user.target" ];
    path = with pkgs; [
      btrfs-progs
      util-linux
      coreutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "mount-btrfs-loopback" ''
        IMG=/steam2/btrfs.img
        MNT=/steam2/btrfs
        if [ ! -f "$IMG" ]; then
          truncate -s 50G "$IMG"
          mkfs.btrfs "$IMG"
        fi
        mkdir -p "$MNT"
        if ! mountpoint -q "$MNT"; then
          mount -o loop "$IMG" "$MNT"
        fi
        chown chrism:users "$MNT"
      '';
      ExecStop = "${pkgs.util-linux}/bin/umount /steam2/btrfs";
    };
  };

  environment.systemPackages = with pkgs; [
    btrfs-progs
    cifs-utils
    # used by zfs send/receive
    pv
    mbuffer
    lzop
    zstd
    #inputs.winboat.packages.x86_64-linux.winboat
    #freerdp # for winboat
    inputs.herdr.packages."${pkgs.stdenv.hostPlatform.system}".default
    input-leap
    matchbox # for screenrecordings
    # R9700 (RDNA4) monitoring: amdgpu_top is the interactive TUI,
    # rocm-smi/amd-smi are the scriptable nvidia-smi equivalents
    amdgpu_top
    rocmPackages.rocm-smi
    rocmPackages.amdsmi
  ];

  # services.pulseaudio.enable = lib.mkForce true;
  # services.pipewire.enable = lib.mkForce false;
  # services.pipewire.jack.enable = lib.mkForce false;
  # services.pipewire.alsa.enable = lib.mkForce false;
  # services.pipewire.pulse.enable = lib.mkForce false;

  security.pam.loginLimits = [
    {
      domain = "*";
      type = "soft";
      item = "nofile";
      value = "65536";
    }
    {
      domain = "*";
      type = "hard";
      item = "nofile";
      value = "1048576";
    }
    {
      domain = "*";
      type = "hard";
      item = "core";
      value = "0";
    }
  ];

  systemd.services.klangk = {
    description = "Klangk (test deployment, #1546)";
    after = [ "network.target" ];
    # Auto-start disabled: won't start at boot or on-rebuild, but remains
    # manually startable via `systemctl start klangk`.
    wantedBy = lib.mkForce [ ];
    serviceConfig = {
      # Self-contained checkout at /tmp/temp-klangk (shallow clone of main).
      # `devenv shell -- klangkd` runs klangkd with the checkout's full
      # devenv toolchain on PATH (nginx, podman, etc.) — dotenv is disabled
      # (-O dotenv.enable:bool false), so no .env is loaded; config comes only
      # from /tmp/temp-klangk/state/klangkd.yaml (+ devenv.nix's infra env for
      # state_dir/data_dir). Serves browser :28997 + egress :28995.
      ExecStart = "${pkgs.devenv}/bin/devenv --quiet -O dotenv.enable:bool false shell -- klangkd --config /tmp/temp-klangk/state/klangkd.yaml";
      Environment = "DEVENV_TUI=false";
      User = "chrism";
      Group = "users";
      WorkingDirectory = "/tmp/temp-klangk";
      # nginx's config opens `access_log /dev/stdout; error_log stderr;` by
      # path (/proc/self/fd/1). Under systemd the inherited stdout fd is a
      # journald socket that can't be reopened by path, so nginx fails with
      # `open() "/dev/stdout" failed`. Route the unit's stdout/stderr to a
      # real file so /dev/stdout resolves to an openable regular file.
      StandardOutput = "append:/tmp/temp-klangk/state/klangkd.stdout.log";
      StandardError = "append:/tmp/temp-klangk/state/klangkd.stderr.log";
      Restart = "on-failure";
      RestartSec = 5;
    };
    path = [ "/run/wrappers" ];
  };

  # --- #1546: declarative NixOS container that acts as a non-localhost HTTPS
  # reverse proxy in front of the klangk service above. The container has its
  # own network namespace + a non-loopback veth IP (10.100.0.2), so klangk's
  # nginx sees $remote_addr=10.100.0.2 — faithfully simulating a proxy on a
  # separate host. It terminates TLS (self-signed cert) and reverse-proxies to
  # the host's klangk browser listener (0.0.0.0:28997) reached via the host
  # bridge IP (10.100.0.1). KLANGK_TRUSTED_PROXY_CIDRS in the klangkd config
  # includes 10.100.0.0/24 so X-Forwarded-* / X-Real-IP are honored.
  #
  # Caddy is used (not nginx) because the NixOS nginx module emits a duplicate
  # Host header on the upstream request (HTTP/2 :authority + proxy_set_header
  # Host interaction) that the klangk upstream correctly rejects with 400 per
  # RFC 7230 §5.4. Caddy's reverse_proxy sends a single, well-formed Host.
  # The point of #1546 is to validate klangk's proxy-trust behavior behind an
  # *arbitrary* well-behaved proxy, not to debug a specific proxy's quirks.
  containers.klangk-proxy = {
    # Manual start only (matches the klangk service's wantedBy = []).
    autoStart = false;
    privateNetwork = true;
    hostAddress = "10.100.0.1";
    localAddress = "10.100.0.2";
    # The container reaches the host's klangk browser listener directly at
    # 10.100.0.1:28997 (klangk binds 0.0.0.0, option a, #1546).
    bindMounts = {
      "/etc/klangk-proxy/certs" = {
        hostPath = "/tmp/temp-klangk/state/certs";
        isReadOnly = true;
      };
    };
    config =
      { config, pkgs, ... }:
      {
        # declarative containers are separate NixOS evals; without this
        # nixpkgs >= 26.05 emits "stateVersion is not set" at eval time.
        # Ephemeral test container (caddy only, manual start), no stateful
        # services, so current release is fine.
        system.stateVersion = "26.05";
        services.caddy = {
          enable = true;
          # Self-signed internal cert (Caddy's tls internal) terminates HTTPS
          # on :443. reverse_proxy forwards to the host bridge IP. Caddy sets
          # X-Forwarded-For / X-Forwarded-Proto / a single Host by default.
          extraConfig = ''
            :443 {
              tls /etc/klangk-proxy/certs/klangk-test.crt /etc/klangk-proxy/certs/klangk-test.key
              reverse_proxy 10.100.0.1:28997 {
                header_up X-Forwarded-Proto https
                header_up X-Real-IP {remote_host}
              }
            }
          '';
        };
        networking.firewall.allowedTCPPorts = [ 443 ];
      };
  };

  systemd.services.soliplex = {
    description = "Soliplex";
    after = [ "network.target" ];
    # Auto-start disabled: won't start at boot or on-rebuild, but remains
    # manually startable via `systemctl start soliplex`.
    wantedBy = lib.mkForce [ ];
    serviceConfig = {
      ExecStart = "${pkgs.devenv}/bin/devenv processes up";
      Environment = "DEVENV_TUI=false";
      User = "chrism";
      Group = "users";
      WorkingDirectory = "/home/chrism/projects/soliplex/devenv";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # klangk CI now runs on the klangk-ci VM (two runners, label "nix"); the
  # host-side runner was retired when the VM proved green. The PAT secret
  # itself lives in roles/gh-jit-pool.nix now.

  # Autostart the klangk-ci VM at boot (system-level unit, independent of
  # any login session). The VM closure is resolved at NixOS evaluation time
  # from the klangk-ci nixosConfiguration, so `nixos-rebuild switch` on
  # keithmoon automatically picks up klangk-ci config changes and restarts
  # the VM with the new closure — no manual vmout step needed.
  #
  # DISABLED since the JIT pools (gh-jit-pools below) replaced it: the
  # long-lived multi-runner VM's shared state caused every class of e2e
  # flake we chased (stale sessions, leaked podman state, ghost nix DB
  # entries). Keep the unit definition for rollback.
  systemd.services.klangk-ci-vm =
    let
      vmClosure = inputs.self.nixosConfigurations.klangk-ci.config.system.build.vm;
      bootScript = pkgs.writeShellScript "klangk-ci-vm-boot" (
        builtins.replaceStrings [ "@vmClosure@" ] [ "${vmClosure}" ] (
          builtins.readFile ../scripts/klangk-ci-vm-boot.sh
        )
      );
    in
    {
      description = "klangk-ci GitHub Actions runner VM (QEMU/KVM)";
      after = [
        "network.target"
        "libvirtd.service"
      ];
      wantedBy = lib.mkForce [ ];
      serviceConfig = {
        Type = "simple";
        User = "chrism";
        Group = "users";
        ExecStart = "${bootScript}";
        KillMode = "mixed";
        TimeoutStopSec = 60;
        Restart = "on-failure";
        RestartSec = 10;
      };
    };

  # GitHub Actions JIT runner pools (roles/gh-jit-pool.nix): each named
  # instance polls one repo's queued jobs (label "nix") and boots one
  # disposable klangk-jit VM per job with a just-in-time runner token —
  # the same closure for both repos; only the queue differs. Replaces the
  # long-lived klangk-ci VM above. thinknix52 runs the same role (disabled)
  # with laptop-sized klangk-jit52 VMs.
  services.gh-jit-pools = {
    klangk = {
      enable = true;
      repo = "mcdonc/klangk";
      maxVms = 5;
      tokenSecret = "github-runner-klangk";
    };

    # msks (github:mcdonc/msks): same disposable klangk-jit VMs, the
    # mcdonc/msks job queue. The pool's runner VM already carries the
    # msks lanes' needs: the devenv toolchain, and nested KVM (the ci
    # user rides the kvm group, keithmoon has kvm_intel nested=1) for
    # the real-VM smoke/host-check lanes. To turn it on: create a
    # fine-grained PAT scoped to this one repo with repository
    # permissions Administration (read and write — mints jitconfig,
    # deletes runners) and Actions (read-only — polls the queued-jobs
    # queue), then
    #   agenix -e secrets/github-runner-msks.age
    # (the secrets.nix entry already exists), flip enable to true, and
    # `nixos-rebuild switch`. Jobs opt in from the repo with
    # `runs-on: nix` (smoke-debian.yml already carries the opt-in).
    msks = {
      enable = true;
      repo = "mcdonc/msks";
      maxVms = 3;
      tokenSecret = "github-runner-msks";
      # #1329: the container runner — jobs run at the host's own KVM
      # level, so the nested-VM lanes (nixos-host) run at their
      # bare-metal speed (#1327 measured 4.5x for the VM posture).
      # kernel-level isolation is not needed for these lanes; the
      # klangk pool above stays on the VM.
      runnerKind = "container";
    };
  };

  services.strata.enable = false;
  # llama.cpp off (2026-12-20): freeing the 3060's VRAM for the desktop.
  # (The guild service no longer rides on llama.cpp — it serves via
  # radiance at 127.0.0.1:8000. The rule still holds: disable
  # services.guild when the engine it points at is down, or it
  # advertises a model that isn't there.)
  services.llamacpp.enable = false;

  # R9700 (RDNA4) inference: Radiance serving Qwen4-35B-A3B IQ4R-v4 +
  # DFlash2, port 8000. See roles/radiance.nix for the model registry and
  # the sizing math for both served models (qwen4: 21.1 GiB on-card,
  # ~11 GB headroom for the KDE desktop + KV; switch to Muse Glimmer 1.5
  # 30B with services.radiance.model = "muse-glimmer" — both .rad files
  # stay on disk, and flip pi's settings.json defaultModel with it).
  services.radiance.enable = true;
  services.radiance.model = "qwen4";

  # --- TEST: password-protected page on :8090 ------------------------------
  # Standalone nginx vhost gated by HTTP basic auth, for testing auth
  # wiring end-to-end (curl / browser / proxies). It is the only listener
  # on :8090, so any Host header reaches it. Remove this block when done.
  # NOTE: the apr1 hash below lands world-readable in /nix/store — fine for
  # a throwaway test; for anything real use basicAuthFile with an agenix
  # secret instead.
  services.nginx.virtualHosts."protected-test" = {
    listen = [
      {
        addr = "0.0.0.0";
        port = 8090;
      }
    ];
    root = "${pkgs.writeTextDir "index.html" ''
      <!doctype html>
      <html>
        <head><title>protected test page</title></head>
        <body>
          <h1>It worked.</h1>
          <p>If you can read this, basic auth on :8090 is doing its job.</p>
        </body>
      </html>
    ''}";
    # NB: the module's basicAuth option treats values as plaintext (it
    # prefixes them with {PLAIN} in the generated htpasswd), so to keep a
    # crypt-hashed entry we write the htpasswd ourselves via basicAuthFile.
    basicAuthFile = pkgs.writeText "protected-test.htpasswd" "test:$apr1$4zokz5xU$RvgmtPdcxIDAM8Iw96Gn1.";
  };

  environment.etc."security/limits.conf".text = ''
    # set soft and hard nofile for all users
    * soft nofile 65536
    * hard nofile 1048576
    # disable core dumps
    * hard core 0
  '';

}
