# GitHub Actions JIT runner pools (multi-instance): each named instance
# polls one repo's queued jobs carrying its label ("nix" by default) and
# boots one disposable runner VM per job with a just-in-time runner
# token. Replaced the long-lived multi-runner klangk-ci VM (kept in
# keithmoon.nix for rollback). The pool script (../../scripts/gh-jit-pool.sh)
# and the VM closure are resolved at evaluation time; each instance's PAT
# comes from its own agenix secret (tokenSecret, which must list this
# host's key in secrets/secrets.nix).
#
# Instances: "klangk" (mcdonc/klangk e2e jobs) on keithmoon, "msks"
# (mcdonc/msks real-VM lanes) on keithmoon once its PAT exists — see the
# services.gh-jit-pools blocks in hosts/keithmoon.nix and
# hosts/thinknix52.nix.
#
# Multiple hosts may run pools against the same repo's job queue: each
# pool names its JIT runners with its own runnerNamePrefix (so
# stale-runner pruning never touches another host's registrations) and
# the script kills runners that booted but lost the assignment race
# after 10 idle minutes.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  # One pool = one repo's job queue. The instance name (the attrsOf key)
  # becomes the systemd unit (gh-jit-pool-<name>) and the state dirs
  # (/var/lib/gh-jit-pool-<name>, /run/gh-jit-pool-<name>).
  poolInstance = {
    options = {
      enable = lib.mkEnableOption "JIT ephemeral runner pool for this repo (per-job VMs)";

      repo = lib.mkOption {
        type = lib.types.str;
        example = "mcdonc/msks";
        description = ''
          owner/repo whose queued jobs this pool serves. All API paths
          the pool touches are repo-scoped, so pools for different repos
          never see each other's jobs or runners.
        '';
      };

      label = lib.mkOption {
        type = lib.types.str;
        default = "nix";
        description = ''
          Label this pool's runners register with; jobs opt in via
          `runs-on: <label>`. The same label name may be reused across
          repos — runner registration is per repo.
        '';
      };

      tokenSecret = lib.mkOption {
        type = lib.types.str;
        example = "github-runner-msks";
        description = ''
          Name of the agenix secret holding the pool's PAT: a
          fine-grained token scoped to this repo with repository
          permissions Administration (read and write — mints jitconfig,
          deletes runners) and Actions (read-only — polls the queued-jobs
          queue). secrets/secrets.nix needs a secrets/<name>.age entry
          listing this host's key; `agenix -e secrets/<name>.age` creates
          the file itself.
        '';
      };

      maxVms = lib.mkOption {
        type = lib.types.ints.positive;
        default = 4;
        description = "Maximum concurrent per-job VMs (i.e. runner slots).";
      };

      vmHost = lib.mkOption {
        type = lib.types.str;
        default = "klangk-jit";
        description = ''
          nixosConfiguration name of the disposable runner VM this pool
          boots. Hosts with less RAM/cores can point this at a resized
          variant (see hosts/klangk-jit52.nix).
        '';
      };

      runnerKind = lib.mkOption {
        type = lib.types.enum [
          "vm"
          "container"
        ];
        default = "vm";
        description = ''
          What the pool boots per job: "vm" (a qemu VM — separate
          kernel, kernel-level isolation, one KVM level deep) or
          "container" (#1329: a systemd-nspawn container — the host's
          own kernel and KVM level, so nested-VM CI lanes run at their
          bare-metal speed; isolation is the nspawn boundary plus the
          disposable per-job root). Jobs opt in with the label either
          way; the runner name prefix and reaping are identical.
        '';
      };

      containerHost = lib.mkOption {
        type = lib.types.str;
        default = "klangk-jit-ctr";
        description = ''
          nixosConfiguration name of the container this pool boots per
          job when runnerKind is "container" (hosts/klangk-jit-ctr.nix
          builds the root skeleton the pool copies and the runner
          service it boots).
        '';
      };

      runnerNamePrefix = lib.mkOption {
        type = lib.types.str;
        default = "jit";
        description = ''
          GitHub runner names are "''${prefix}-vm-<timestamp>-<pid>-<rand>".
          Stale-runner pruning only ever deletes runners matching this
          pool's prefix within its repo, so each host running a pool for
          the same repo needs its own prefix.
        '';
      };
    };
  };

  # The consumers below must stay path-assigned (config.age.secrets /
  # config.systemd.services) with the config.services.gh-jit-pools
  # reference inside the RHS, never a bare `config = mkMerge (...)`:
  # forcing a bare config during module merging would pull
  # config.services.gh-jit-pools into the merge of itself — infinite
  # recursion. (Same shape as nixpkgs' services.github-runners.)
  enabledPools = lib.filterAttrs (
    _: cfg: cfg.enable
  ) config.services.gh-jit-pools;
in
{
  options.services.gh-jit-pools = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule poolInstance);
    default = { };
    description = "Per-repo GitHub Actions JIT ephemeral runner pools (one disposable VM per queued job).";
  };

  config.age.secrets = lib.mkMerge (
    lib.flip lib.mapAttrsToList enabledPools (
      name: cfg: {
        ${cfg.tokenSecret}.file = ../../secrets/${cfg.tokenSecret}.age;
      }
    )
  );

  config.systemd.services = lib.mkMerge (
    lib.flip lib.mapAttrsToList enabledPools (
      name: cfg:
      let
        vm = inputs.self.nixosConfigurations.${cfg.vmHost}.config;
        ctr = inputs.self.nixosConfigurations.${cfg.containerHost}.config;
        poolScript = pkgs.writeShellScript "gh-jit-pool-${name}" (
          builtins.replaceStrings
            [
              "@vmRun@"
              "@ctrRoot@"
              "@runnerKind@"
              "@tokenFile@"
              "@maxVms@"
              "@runnerPrefix@"
              "@repo@"
              "@label@"
              "@stateDir@"
              "@runDir@"
            ]
            [
              "${vm.system.build.vm}/bin/run-${vm.system.name}-vm"
              "${ctr.system.build.containerRoot}"
              cfg.runnerKind
              "${config.age.secrets.${cfg.tokenSecret}.path}"
              (toString cfg.maxVms)
              cfg.runnerNamePrefix
              cfg.repo
              cfg.label
              "/var/lib/gh-jit-pool-${name}"
              "/run/gh-jit-pool-${name}"
            ]
            (builtins.readFile ../../scripts/gh-jit-pool.sh)
        );
      in
      {
        "gh-jit-pool-${name}" = {
          description = "JIT ephemeral runner pool for ${cfg.repo} (per-job VMs)";
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          wantedBy = [ "multi-user.target" ];
          # jq/curl/qemu-img/flock for the pool; the VM run script needs
          # qemu & co.; the container path needs systemd-nspawn (mount
          # and umount resolve through /run/wrappers).
          path = with pkgs; [
            curl
            jq
            qemu_kvm
            util-linux
            systemd
          ];
          serviceConfig = {
            Type = "simple";
            ExecStart = "${poolScript}";
            # Per-job qcow2 disks + console logs live under the state dir
            # (/var/lib — NOT tmpfs, which would bill VM disk writes to RAM);
            # active-VM bookkeeping under the runtime dir.
            StateDirectory = "gh-jit-pool-${name}";
            RuntimeDirectory = "gh-jit-pool-${name}";
            Restart = "always";
            RestartSec = 10;
          };
        };
      }
    )
  );
}
