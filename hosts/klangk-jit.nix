# NixOS VM "klangk-jit" — disposable per-job GitHub Actions runner.
#
# A gh-jit-pool-* service (roles/gh-jit-pool.nix) on the pool host boots
# one fresh copy of this VM for every queued job carrying the pool's
# label ("nix"): the pool passes a just-in-time runner token via the 9p
# xchg share (/tmp/xchg/jitconfig inside the guest, written into the
# per-job TMPDIR before boot), boots with a brand-new sparse qcow2
# rootfs (the nix store arrives read-only from the host, with a
# writable overlay on the fresh rootfs), the runner below executes
# exactly one job (ephemeral JIT registration — whatever repo minted
# the token), and the VM powers off. No state survives a job — stale
# sessions, leaked podman state, and ghost nix DB entries are
# structurally impossible. The VM itself is repo-agnostic: klangk's
# e2e jobs and msks's real-VM lanes run on the same closure.
#
# There is no services.github-runners instance here: registration happens
# per job through the JIT config handed in by the pool.
{
  lib,
  pkgs,
  config,
  modulesPath,
  ...
}:

let
  # Single runner user. Rootless podman is per-user; every job gets a
  # fresh VM, so one user suffices.
  runnerUser = "ci";
  runnerUid = 1101;
  runnerUidStr = toString runnerUid;

  # Read the JIT token from /tmp/xchg/jitconfig — the pool writes it into a
  # per-job TMPDIR before booting the VM; qemu-vm.nix shares $TMPDIR/xchg as
  # a 9p mount at /tmp/xchg inside the guest. This is more reliable than
  # fw_cfg (which silently failed to expose the entry under by_name). Empty
  # (or absent) means a tokenless boot (pool smoke test): power off immediately.
  jitRunnerScript = pkgs.writeShellScript "klangk-jit-runner" ''
    set -euo pipefail
    # DEBUG (#1327 pool-death hunt): the trace lands in the journal,
    # which ExecStopPost dumps to /tmp/xchg/journal.log — the only
    # artifact a dead VM leaves behind.
    set -x
    echo "klangk-jit: runner script starting (pid $$)"
    token="$(cat /tmp/xchg/jitconfig 2>/dev/null || true)"
    if [ -z "''${token// /}" ]; then
      echo "klangk-jit: no jitconfig token present; nothing to do"
      exit 0
    fi
    echo "klangk-jit: token present (length ''${#token}); configuring runner"
    mkdir -p /home/${runnerUser}/runner
    cd /home/${runnerUser}/runner
    # The runner reads .env from its working directory. Variables here
    # reach job steps without per-step export hacks — the runner passes
    # them through to child processes (unlike systemd Environment= which
    # GitHub's runner filters out).
    cat > .env <<DOTENV
    XDG_CACHE_HOME=/home/${runnerUser}/.cache
    XDG_RUNTIME_DIR=/run/user/${runnerUidStr}
    DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/${runnerUidStr}/bus
    DOTENV
    exec ${pkgs.github-runner}/bin/run.sh --jitconfig "$token"
  '';
in
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    (modulesPath + "/virtualisation/qemu-vm.nix")
  ];

  system.stateVersion = "26.05";

  networking.hostId = "6b61a6ad";
  networking.hostName = "klangk-jit";

  users.users.root.password = ""; # serial-console debugging only (per-job VM, no network ingress)
  services.openssh.settings.PermitRootLogin = "prohibit-password";

  # Sizing per concurrent e2e job (xdist workers + container stacks). The
  # pool caps concurrency (MAX_VMS) against keithmoon's 72 cores / 128G.
  virtualisation.diskSize = 51200;
  virtualisation.memorySize = 49152;
  virtualisation.cores = 24;
  virtualisation.graphics = false;
  # Persist the store overlay on the (per-job, disposable) rootfs instead
  # of tmpfs; the nix DB and store upper layer then live and die together.
  virtualisation.writableStoreUseTmpfs = false;
  # No forwarded ports: concurrent per-job VMs would collide, and the job
  # log reaches GitHub through the runner's own connection. qemu's user
  # networking provides outbound access.
  virtualisation.forwardPorts = [ ];

  # Token passing: the pool writes the JIT token into $TMPDIR/xchg/jitconfig
  # before boot; qemu-vm.nix shares $TMPDIR/xchg as a 9p mount at /tmp/xchg
  # inside the guest. No fw_cfg needed.

  # Share the host's nix tarball cache read-only so the guest doesn't
  # re-download nixpkgs/devenv/git-hooks archives (~25s saved per job).
  virtualisation.qemu.options = [
    "-virtfs"
    "local,path=/home/chrism/.cache/nix/tarball-cache-v2,security_model=none,mount_tag=nix-tarball-cache,readonly=on"
  ];

  fileSystems."/home/${runnerUser}/.cache/nix/tarball-cache-v2" = {
    device = "nix-tarball-cache";
    fsType = "9p";
    options = [
      "trans=virtio"
      "version=9p2000.L"
      "cache=loose"
      "ro"
    ];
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
  };

  users.users.${runnerUser} = {
    isNormalUser = true;
    group = runnerUser;
    createHome = true;
    uid = runnerUid;
    # kvm: lanes that boot real microvms inside this VM (msks's smoke/
    # host-check suites run cloud-hypervisor on /dev/kvm) need KVM access
    # for the unprivileged runner. That is nested KVM — the pool hosts
    # run kvm_intel with nested=1 and qemu -cpu max exposes VMX — and
    # NixOS's udev default is /dev/kvm 0666, so this is belt-and-braces
    # against that default ever tightening. klangk's jobs never touch
    # /dev/kvm. The wheel membership (beside the sudo block below)
    # is what makes the runner user's passwordless sudo apply.
    extraGroups = [
      "kvm"
      "wheel"
    ];
    # Rootless podman's systemd cgroup manager needs the user session bus
    # (DBUS_SESSION_BUS_ADDRESS below); linger keeps user@<uid> alive.
    linger = true;
  };
  users.groups.${runnerUser} = { };

  virtualisation.podman = {
    enable = true;
    dockerSocket.enable = false;
  };

  # systemd 260+ defaults to hidepid=invisible for user@UID services, which
  # makes the kernel reject proc mounts inside nested user namespaces
  # ("VFS: Mount too revealing" → crun "mount proc: Operation not
  # permitted"). hidepid=0 is safe on a single-tenant throwaway CI VM.
  boot.specialFileSystems."/proc".options = [ "hidepid=0" ];

  environment.systemPackages = with pkgs; [
    git
    git-lfs
    devenv
    # Profiling the lanes that run here (#1327: the nested-VM lanes
    # run several times slower in this VM than on the pool host's
    # bare metal, and the cause is not yet measured). perf and
    # trace-cmd read the guest's own kernel; strace and ltrace the
    # daemons under test.
    perf
    trace-cmd
    strace
    ltrace
    sysstat
  ];

  # Passwordless sudo for the runner user. The VM is single-tenant and
  # disposable (one job per boot, nothing survives it), so the usual
  # reasons to withhold root do not apply, and root is what profiling
  # needs: perf_event_paranoid, /proc/sys/vm/drop_caches, tracefs, and
  # attaching strace to another uid's daemon. Jobs that need it opt in
  # with `sudo`; the rest are unaffected.
  security.sudo.enable = true;
  security.sudo.wheelNeedsPassword = false;
  # Let unprivileged perf still work when a job forgets sudo; the VM
  # has no other users to protect.
  boot.kernel.sysctl."kernel.perf_event_paranoid" = 1;

  # Import the host's nix DB so the guest can resolve all host store paths
  # (visible read-only over 9p) without re-downloading or re-evaluating.
  # The pool copies the host's db.sqlite into the xchg dir before boot.
  systemd.services.nix-import-host-db = {
    description = "Import host nix DB from xchg share";
    after = [ "nix-daemon.service" ];
    wants = [ "nix-daemon.service" ];
    before = [ "klangk-jit-runner.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      StandardOutput = "tty";
      StandardError = "tty";
      TTYPath = "/dev/ttyS0";
      TTYReset = false;
      TTYVHangup = false;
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

  # One JIT registration per boot: run.sh --jitconfig executes exactly one
  # job, then exits (GitHub deregisters the runner). Power off afterwards
  # either way — success or failure — so the pool reaps the VM.
  systemd.services.klangk-jit-runner = {
    description = "klangk JIT ephemeral GitHub Actions runner (one job per boot)";
    after = [
      "network-online.target"
      "nix-import-host-db.service"
    ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];

    # Warm the ci user's rootless podman session once before the runner
    # listens, so the job's first userns setup (pause process, SUID
    # newuidmap) never races logind.
    serviceConfig.ExecStartPre = "+${pkgs.writeShellScript "warm-podman-jit" ''
      echo "klangk-jit: warming podman session"
      runuser -u ${runnerUser} -- \
        env HOME=/home/${runnerUser} \
        XDG_RUNTIME_DIR=/run/user/${runnerUidStr} \
        DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/${runnerUidStr}/bus \
        /run/current-system/sw/bin/podman unshare true >/dev/null 2>&1 || true
      echo "klangk-jit: podman warm done"
    ''}";

    serviceConfig = {
      User = runnerUser;
      Group = runnerUser;
      Type = "simple";
      # Must exist before the unit starts: systemd chdir()s here before
      # running ANY command (incl. ExecStartPre), so it cannot be the
      # runner dir (that is created by the ExecStart script itself).
      WorkingDirectory = "/home/${runnerUser}";
      # DEBUG (#1327 pool-death hunt): journal+console — the tty alone
      # lost the script's output on the dying boots, and the journal is
      # what ExecStopPost dumps to /tmp/xchg/journal.log for a dead VM.
      StandardOutput = "journal+console";
      StandardError = "journal+console";
      # /run/wrappers/bin first: the SUID newuidmap/newgidmap wrappers must
      # shadow any non-SUID copies. This unit carries no systemd sandbox
      # restrictions — podman-in-jobs needs namespaces, delegated cgroups,
      # and full capabilities for its SUID helpers.
      Environment = [
        "PATH=/run/wrappers/bin:/run/current-system/sw/bin"
        "HOME=/home/${runnerUser}"
        "XDG_CACHE_HOME=/home/${runnerUser}/.cache"
        "XDG_RUNTIME_DIR=/run/user/${runnerUidStr}"
        "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/${runnerUidStr}/bus"
      ];
      ExecStart = "${jitRunnerScript}";
      ExecStopPost = [
        # Dump the journal to xchg so the pool's host can inspect it
        # after the VM powers off (guest journal is otherwise unreachable).
        "+${pkgs.writeShellScript "dump-journal" ''
          journalctl --no-pager > /tmp/xchg/journal.log 2>&1 || true
        ''}"
        "+/run/current-system/sw/bin/systemctl poweroff"
      ];
      Restart = "no";
      # If the runner hangs on stop (e.g. cancelled job), kill it after
      # 30s so ExecStopPost (journal dump + poweroff) can proceed.
      TimeoutStopSec = 30;
      # One job (plus image builds) fits comfortably; guard runaway logs.
      LogRateLimitIntervalSec = "0";
    };
  };
}
