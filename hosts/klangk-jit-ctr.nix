# NixOS container "klangk-jit-ctr" — the L1 counterpart of the
# klangk-jit VM (#1327's structural fix prototype).
#
# The JIT pool's qemu VM puts every job one KVM level deep: the
# nixos-host lane's test VMs then run at L2 and the workspace
# microvm at L3, and every IO crosses an extra virtio pair — the
# measured cost is a 2x guest CPU tax and multi-hop read latency
# that no host-side storage tuning reaches (the same check runs
# 248s on this host's bare metal against ~1100s in the pool VM).
# This container runs the SAME job flow at the host's own level:
# systemd-nspawn boots it with the host's /dev/kvm bound in, so the
# test VMs the job boots run at L1 and the microvm at L2 — the
# bare-metal posture, with the disposability the pool needs
# (volatile overlay root, per-job store overlay upper, nothing
# survives the job).
#
# The launch (host side, per job):
#   systemd-nspawn --boot -D <wrapper root with real nix/ dirs> \
#     --volatile=overlay \
#     --bind-ro=/nix/store:/nix/store \
#     --bind=/dev/kvm \
#     --bind=<jobdir>/nix-rw:/nix-rw \
#     --bind=<jobdir>/xchg:/tmp/xchg \
#     --machine=msks-jit-ctr-<vmid>
#
# Shares the host network namespace (no veth/DHCP to configure);
# the runner user carries the kvm group and passwordless sudo the
# profiling jobs need.
{
  lib,
  pkgs,
  modulesPath,
  ...
}:

let
  runnerUser = "ci";
  runnerUid = 1101;
  runnerUidStr = toString runnerUid;
in
{
  boot.isContainer = true;

  networking.hostName = "klangk-jit-ctr";
  # Shared host network: the container's resolv.conf and interfaces
  # are the host's own.
  networking.useDHCP = false;
  networking.useNetworkd = lib.mkForce false;

  # The writable store: an overlay whose lower layer is the host's
  # store (bound read-only at /nix/.ro-store) and whose upper layer
  # is the per-job directory the launcher binds at /nix-rw. Must be
  # up before nix-daemon: the daemon serves the overlaid store.
  systemd.services.nix-store-overlay = {
    description = "Writable overlay for the nix store (per-job upper)";
    after = [ "local-fs.target" ];
    before = [
      "nix-daemon.service"
      "nix-import-host-db.service"
    ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "mount-store-overlay" ''
        set -euo pipefail
        PATH=/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin
        export PATH
        mkdir -p /nix-rw/store-upper /nix-rw/store-work
        mount -t overlay overlay \
          -o lowerdir=/nix/store,upperdir=/nix-rw/store-upper,workdir=/nix-rw/store-work \
          /nix/store
        echo "store overlay mounted"
      '';
    };
  };

  # Import the host's nix DB (the launcher copies it into xchg): the
  # guest then resolves every host store path as valid, so jobs hit
  # the store instead of rebuilding (#1327's prefetch pairs with
  # this).
  systemd.services.nix-import-host-db = {
    description = "Import host nix DB from xchg share";
    after = [
      "nix-daemon.service"
      "nix-store-overlay.service"
    ];
    wants = [ "nix-daemon.service" ];
    before = [ "klangk-jit-runner.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "nix-import-host-db" ''
        db="/tmp/xchg/host-nix-db.sqlite"
        if [ -f "$db" ]; then
          echo "nix-import-host-db: replacing guest DB with host DB ($(stat -c%s "$db") bytes)"
          cp "$db" /nix/var/nix/db/db.sqlite
          echo "nix-import-host-db: done"
        else
          echo "nix-import-host-db: no host DB in xchg, skipping"
        fi
      '';
    };
  };

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [
      "root"
      runnerUser
    ];
    # The checks carry requiredSystemFeatures kvm+nixos-test; the
    # container has /dev/kvm bound in, so it can build them.
    system-features = [
      "kvm"
      "nixos-test"
      "benchmark"
      "big-parallel"
    ];
  };

  users.users.${runnerUser} = {
    isNormalUser = true;
    group = runnerUser;
    createHome = true;
    uid = runnerUid;
    # /dev/kvm access for the lanes that boot microvms, and sudo for
    # profiling — the container is single-tenant and disposable.
    extraGroups = [
      "kvm"
      "wheel"
    ];
  };
  users.groups.${runnerUser} = { };
  security.sudo.enable = true;
  security.sudo.wheelNeedsPassword = false;

  environment.systemPackages = with pkgs; [
    git
    git-lfs
    devenv
    perf
    strace
    sysstat
  ];

  # One JIT registration per boot (same flow as the VM): the token
  # arrives via the /tmp/xchg bind; run.sh executes exactly one job,
  # then exits and the container powers off.
  systemd.services.klangk-jit-runner = {
    description = "klangk JIT ephemeral GitHub Actions runner (container variant)";
    after = [
      "network-online.target"
      "nix-import-host-db.service"
      "nix-store-overlay.service"
    ];
    wants = [ "network-online.target" ];
    # The ci user is created by activation on the volatile overlay;
    # wait for it (systemd resolves the User= at spawn time).
    serviceConfig.ExecStartPre = pkgs.writeShellScript "wait-for-ci" ''
      for i in $(seq 1 30); do
        getent passwd ci >/dev/null 2>&1 && exit 0
        sleep 0.2
      done
      echo "wait-for-ci: the ci user never appeared" >&2
      exit 1
    '';
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      User = runnerUser;
      Group = runnerUser;
      Type = "simple";
      WorkingDirectory = "/home/${runnerUser}";
      StandardOutput = "journal+console";
      StandardError = "journal+console";
      Environment = [
        "PATH=/run/current-system/sw/bin"
        "HOME=/home/${runnerUser}"
        "XDG_CACHE_HOME=/home/${runnerUser}/.cache"
      ];
      ExecStart = pkgs.writeShellScript "klangk-jit-runner" ''
        set -euo pipefail
        echo "klangk-jit-ctr: runner script starting (pid $$)"
        token="$(cat /tmp/xchg/jitconfig 2>/dev/null || true)"
        if [ -z "''${token// /}" ]; then
          echo "klangk-jit-ctr: no jitconfig token present; nothing to do"
          exit 0
        fi
        echo "klangk-jit-ctr: token present (length ''${#token}); configuring runner"
        mkdir -p /home/${runnerUser}/runner
        cd /home/${runnerUser}/runner
        exec ${pkgs.github-runner}/bin/run.sh --jitconfig "$token"
      '';
      ExecStopPost = [
        "+${pkgs.writeShellScript "dump-journal" ''
          journalctl --no-pager > /tmp/xchg/journal.log 2>&1 || true
        ''}"
        "+/run/current-system/sw/bin/systemctl poweroff"
      ];
      Restart = "no";
    };
  };

  system.stateVersion = "26.05";
}
