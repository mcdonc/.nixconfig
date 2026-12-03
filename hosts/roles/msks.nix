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

    # Host shares: the roots a workspace's host-path mounts may
    # resolve under (docs/config.md, `mount_host_roots`). Unset allows
    # nothing; the databricks workspace's import (#1333) carries a
    # /mnt/sixfeetup share backed by this path.
    settings.mount_host_roots = [ "/home/chrism/projects" ];

    # The workspace LLM proxy (#259): passthrough mode — every model
    # request a workspace makes rides this entry to the z.ai API. The
    # generated msksd.yaml lands in the store world-readable, so the key
    # stays behind file: indirection at a path only the msksd user reads
    # (the agenix re-declaration below decrypts the same encrypted file
    # a second time under its own name and ownership).
    settings.llm_models = [
      {
        model_name = "*";
        litellm_params = {
          api_key = "file:/run/agenix/zai-authtoken-msksd";
          api_base = "https://api.z.ai/api/coding/paas/v4";
        };
        model_info = {
          max_input_tokens = 1048576;
          max_output_tokens = 65536;
        };
      }
    ];
  };

  # The z.ai token for the system daemon: chrism3, a token the
  # dev-mode daemon and the coding sessions leave alone, decrypted
  # here under the msksd user's ownership (agenix renders one
  # /run/agenix entry per declaration, so the chrism-owned copy
  # stays untouched).
  age.secrets.zai-authtoken-msksd = {
    file = ../../secrets/zai-authtoken-chrism3.age;
    owner = "msksd";
    group = "msksd";
    mode = "0400";
  };

  # Decrypt before the daemon starts: the proxy reads the key file
  # when a workspace's LLM surface arms.
  systemd.services.msksd = {
    after = [ "run-agenix.service" ];
    wants = [ "run-agenix.service" ];
  };
}
