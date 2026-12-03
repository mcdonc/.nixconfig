# Pre-build mcdonc/msks's pool-lane checks on the host (#1327).
#
# The JIT pool VM imports this host's nix DB at boot and shares the
# store read-only, so any path built here is a store hit for every
# pool job: the nixos-host lane's ~4-minute cold build phase (the
# guest archive plus the test closure) collapses to seconds. The
# service follows origin/main through the user's checkout (a fetch
# only — the worktree is never touched) and builds both host checks
# from the pinned commit. Nice/idle scheduling keeps it out of the
# way of pool VMs; a no-change run evaluates in seconds.
{ pkgs, ... }:
{
  systemd.services.msks-checks-prefetch = {
    description = "Pre-build mcdonc/msks host checks for the JIT pool (#1327)";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      User = "chrism";
      Nice = 10;
      IOSchedulingClass = "idle";
      TimeoutStartSec = "45min";
    };
    path = with pkgs; [
      git
      nix
    ];
    script = ''
      set -u
      cd /home/chrism/projects/msks
      git fetch origin main --quiet || true
      sha=$(git rev-parse origin.main 2>/dev/null || git rev-parse origin/main) || exit 0
      echo "prefetch: building mcdonc/msks@$sha checks"
      nix build "github:mcdonc/msks/$sha#checks.x86_64-linux.host" --no-link --option warn-dirty false 2>&1 | tail -2
      nix build "github:mcdonc/msks/$sha#checks.x86_64-linux.host-tcp" --no-link --option warn-dirty false 2>&1 | tail -2
      echo "prefetch: done"
    '';
  };

  systemd.timers.msks-checks-prefetch = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*:0/30";
      Persistent = true;
      Unit = "msks-checks-prefetch.service";
    };
  };
}
