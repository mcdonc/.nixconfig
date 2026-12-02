# msks (github:mcdonc/msks): the msksd workspace-microvm daemon plus
# the `msks` client, per docs/nixos.md in the mcdonc/msks repo.
#
# What the bare enable below gives this host:
#   - msksd.service at boot, run as the dedicated `msksd` system user,
#     with workspace VMs first-level on the host's /dev/kvm (kvm group)
#   - the API on the unix socket /run/msks/msksd.sock with
#     peer-credential auth: no token, no TLS. `operators` names the
#     local accounts that may connect (the socket's `msks` group)
#   - the msks/msksd/msks-term-popup/msks-setup-* binaries on PATH for
#     every user, and /etc/msks/msks.yaml pointing the client at the
#     socket. programs.msks is on by default under the daemon; a user's
#     own ~/.config/msks/msks.yaml overrides the system file key by key
#   - the egress stack: an nftables masquerade behind the default-route
#     interface, resolved at each unit start. Set
#     services.msksd.egress.uplink when the default route is not the
#     uplink to NAT behind
#
# To develop against the local checkout instead of the published flake,
# change the input in flake.nix to: msks.url = "path:/home/chrism/projects/msks";
{
  inputs,
  pkgs,
  ...
}:

{
  imports = [ inputs.msks.nixosModules.msks ];

  services.msksd = {
    enable = true;

    # Accounts that run `msks` on this host. Each joins the `msks` group
    # that shares the socket. Membership takes effect at next login.
    operators = [ "chrism" ];
  };

  # A fresh daemon starts with an empty image catalog, and `msks create`
  # refuses until the catalog holds an image. Two ways to fill it:
  #
  # 1. Seed the flake's own guest archive (commented out below). The
  #    archive joins the system closure, and the daemon imports it into
  #    its catalog at every start:
  # services.msksd.seedImages = [
  #   inputs.msks.packages.${pkgs.stdenv.hostPlatform.system}.guest-image-debian
  # ];
  #
  # 2. Or import from the published channel: run `msks`, press `i` on the
  #    workspace list, and pick a row from the images page.
}
