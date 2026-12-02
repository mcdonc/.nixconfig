# Passwordless restart/status of the JIT pool services only.
#
# The pools are restarted frequently while iterating on JIT runner
# bring-up; a scoped NOPASSWD rule avoids the password prompt each time
# without re-enabling blanket passwordless sudo. Matches bare `systemctl`
# too — /run/wrappers/bin/systemctl is what a normal shell resolves to.
# The msks rules exist before that pool is enabled (harmless: the unit
# simply does not exist yet), so enabling it later needs no sudo change.
{ ... }:

let
  poolUnits = [
    "gh-jit-pool-klangk"
    "gh-jit-pool-msks"
  ];
  systemctl = command: unit: {
    command = "/run/current-system/systemd/bin/systemctl ${command} ${unit}.service";
    options = [ "NOPASSWD" ];
  };
  systemctlWrapped = command: unit: {
    command = "/run/wrappers/bin/systemctl ${command} ${unit}.service";
    options = [ "NOPASSWD" ];
  };
in
{
  security.sudo.extraRules = [
    {
      groups = [ "wheel" ];
      commands = builtins.concatMap (
        unit:
        [
          (systemctl "restart" unit)
          (systemctl "status" unit)
          (systemctlWrapped "restart" unit)
          (systemctlWrapped "status" unit)
        ]
      ) poolUnits;
    }
  ];
}
