# NixOS container "klangk-jit-ctr" — the L1 JIT runner (#1329).
#
# The JIT pool's qemu VM puts every job one KVM level deep: the
# nixos-host lane's test VMs then run at L2 and the workspace microvm
# at L3, and every IO crosses an extra virtio pair — the measured cost
# is a 2x guest CPU tax and a multi-hop read path that no host-side
# storage tuning reaches (#1327: the same check runs 248s on this
# host's bare metal against ~1100s in the pool VM). This container
# runs the SAME job flow at the host's own level: the test VMs the
# job boots run under the host's KVM (L1) and the workspace microvm
# at L2 — the bare-metal posture, with the pool's disposability.
#
# The launch (host side, per job — see scripts/gh-jit-pool.sh's
# container branch):
#   rootfs: a per-job copy of system.build.containerRoot (a tiny
#     skeleton: sbin/init → the closure's init, an empty etc that
#     activation populates, mountpoint dirs) — the LXC/proxmox shape,
#     so the NixOS init's activation runs unmodified;
#   --bind=<job>/store:/nix/store — a host-managed overlay whose
#     lower is the host's store and whose upper is the job's own dir:
#     the container's store is writable, per-job, and vanishes at reap
#     (no mount privileges needed inside);
#   --bind=<job>/nix-var:/nix/var/nix — the per-job nix state,
#     seeded with the host's db.sqlite by the pool (so every host
#     store path is already valid for the job — pairs with the
#     msks-checks-prefetch timer);
#   --bind=/dev/kvm — the lanes boot real guests;
#   --bind=<job>/xchg:/tmp/xchg — the JIT token in, the journal dump
#     out.
#
# The container shares the host's kernel and network namespace. The
# isolation story is the nspawn boundary plus the disposable root,
# not a separate kernel: keep the VM pool (klangk-jit) for jobs that
# need that boundary. It also shares the host's uid space (the nspawn
# launch sets no --private-users), which is why the build users are
# pinned to their own uid band below (#7) — a shared nixbld uid is
# what let host-side build sweeps kill the container's builders.
# Rootless podman is NOT set up here — the msks lanes never touch it;
# klangk's e2e jobs stay on the VM pool.
{
  lib,
  pkgs,
  config,
  ...
}:

let
  runnerUser = "ci";
  runnerUid = 1101;
  # NB (#7 geometry): this uid is fixed and sits in the host's
  # regular-user band (1000-29999); keithmoon has no user there and
  # nix's killUser sweeps only ever target build users, but a future
  # host account at 1101 would share identity with the runner the
  # same way the nixbld band used to — keep host users clear of it.
  runnerUidStr = toString runnerUid;
  # #7: the container's build-user band, for the disjointness
  # assertion below.
  nrBuildUsers = config.nix.nrBuildUsers;
  bandFirst = config.users.users.nixbld1.uid or 0;
  bandLast = config.users.users."nixbld${toString nrBuildUsers}".uid or 0;
in
{
  boot.isContainer = true;

  networking.hostName = "klangk-jit-ctr";
  # Shared host network: the container's interfaces and resolver are
  # the host's own.
  networking.useDHCP = false;
  networking.useHostResolvConf = true;

  # The skeleton the pool copies per job: the LXC/proxmox-lxc shape.
  # sbin/init (the closure's init: activation, then systemd as PID 1)
  # is what systemd-nspawn --boot execs; the empty etc is populated by
  # activation; nix/store and nix/var/nix are the bind mountpoints
  # (the store overlay and the per-job nix state); os-release is a
  # real file because nspawn checks it before booting.
  system.build.containerRoot = pkgs.runCommand "klangk-jit-ctr-rootfs" { } ''
    mkdir -p $out/rootfs
    cd $out/rootfs
    mkdir -p etc sbin nix/store nix/var/nix tmp run var root home dev proc sys
    ln -s ${config.system.build.toplevel}/init sbin/init
    cp ${config.system.build.toplevel}/etc/os-release etc/os-release
  '';

  # #7: keep this container's nixbld users off the host's band.
  #
  # The nspawn launch sets no --private-users, so the container's
  # uids are the host's — and nixpkgs gives both sides' nixbld users
  # the same 30001+ ids (nixos' config/nix.nix builds its build users
  # from the ids table's nixbld entries). When any HOST-side nix build
  # finishes a derivation, the daemon's killUser helper (setuid to
  # that build user) sweeps the uid's leftover processes with
  # kill(-1, SIGKILL); kill(-1) from a host process reaches every
  # process the uid may signal, in the host's pid namespace and its
  # descendants — this container is one, so a host build finishing
  # SIGKILLs the container's live builder mid-job (msks's "builder
  # failed due to signal 9" lane failures; the bpftrace trap
  # evidence is in the issue). Moving THIS side is the cheap fix: the
  # rootfs is rebuilt per job, nothing persists across jobs, and
  # nothing crosses the boundary by build-user identity — host store
  # paths are root:root, and the store overlay + per-job nix state
  # are pool-created root-owned dirs. 61000+ is the free gap between
  # the host's nixbld band (30000-31000, nixpkgs' ids table) and
  # systemd's DynamicUser range (61184-65519, systemd.exec(5)).
  # The gid moves too: same ids-table entry point. One wrinkle it
  # does NOT change: nixpkgs' stage-2-init.sh hardcodes
  # `chown 0:30000; chmod 1775` on /nix/store before users exist, so
  # every boot leaves the container's store bind (the overlay root,
  # host-visible as the job's store dir) owned by the HOST's nixbld
  # gid; the daemon doesn't correct it, nothing inside resolves gid
  # 30000 anymore, and builds don't depend on the store dir's group
  # (verified both ways: builds succeed with the dir at root:root
  # 755 and at root:30000 1775). The host-visible exposure that
  # leaves — host build users can group-write the job's store-dir
  # root — predates this change and is identical on both bands.
  # mkForce because ids.nix assigns these keys itself.
  ids.uids.nixbld = lib.mkForce 61000;
  ids.gids.nixbld = lib.mkForce 61000;

  assertions = [
    {
      # #7: the invariant the ids override above buys — the
      # container's build-user band [nixbld1, nixbld<nrBuildUsers>]
      # must never intersect the host's nixbld band (30001-31000: a
      # shared uid is what let host-side sweeps kill the builders) or
      # systemd's DynamicUser range (61184-65519: this container's
      # own sweeps must not be able to hit a dynamic-uid service).
      # The band's END is checked, not just its head: a bumped
      # nrBuildUsers that pushes the last user into a forbidden range
      # fails here instead of silently re-opening #7. No build users
      # at all (auto-allocate-uids, or nrBuildUsers 0) passes
      # vacuously.
      assertion =
        bandFirst == 0
        || ((bandLast < 30001 || bandFirst > 31000) && (bandLast < 61184 || bandFirst > 65519));
      message = "klangk-jit-ctr: the container's nixbld uid band (${toString bandFirst}..${toString bandLast}) intersects the host's nixbld band (30001-31000) or systemd's DynamicUser range (61184-65519); the pool container needs its own disjoint build-user band (issue #7).";
    }
  ];

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Nix's sandbox check mounts a fresh /proc in a new user+pid
    # namespace; the kernel only allows that over a pid namespace the
    # new user namespace owns, and this container's pid namespace is
    # owned by the host's initial one (nspawn made it), so the check
    # fails and every build refuses to run. The container IS the
    # sandbox here: one job per boot, a disposable root, a per-job
    # store overlay whose writes stay in the job's directory, and
    # nothing survives the reap — the isolation the build sandbox
    # would provide is provided by the container instead.
    sandbox = false;
    trusted-users = [
      "root"
      runnerUser
    ];
    # The checks the jobs build declare requiredSystemFeatures
    # kvm+nixos-test; /dev/kvm is bound in, so both hold.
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
    # /dev/kvm for the lanes that boot guests, and sudo for profiling
    # — the container is single-tenant and disposable.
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

  # One JIT registration per boot (the same flow as the VM): the token
  # arrives via the /tmp/xchg bind; run.sh executes exactly one job,
  # then exits and the container powers off — the pool reaps the job
  # dir either way.
  systemd.services.klangk-jit-runner = {
    description = "klangk JIT ephemeral GitHub Actions runner (container variant)";
    after = [
      "network-online.target"
      "nix-daemon.service"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      User = runnerUser;
      Group = runnerUser;
      Type = "simple";
      # Must exist before the unit starts: systemd chdir()s here before
      # running any command.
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
        # The runner reads .env from its working directory and passes
        # the variables through to job steps.
        cat > .env <<DOTENV
        XDG_CACHE_HOME=/home/${runnerUser}/.cache
        DOTENV
        exec ${pkgs.github-runner}/bin/run.sh --jitconfig "$token"
      '';
      ExecStopPost = [
        # Dump the journal to xchg so the pool's host can read why a
        # job VM died (the container root is deleted at reap).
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
