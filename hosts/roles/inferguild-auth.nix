# Machine-wide GitHub credentials for fetching private flake inputs
# (e.g. inferguild). The token lives only inside the agenix secret
# (netrc format, machines: api.github.com, github.com, codeload,
# objects.githubusercontent.com); nix is pointed at the rendered file
# by path, so no token value ever lands in git or the nix store.
# A missing file just means unauthenticated fetches, not a hard failure.
{ config, ... }:
{
  age.secrets."inferguild-github-key" = {
    file = ../../secrets/inferguild-github-key.age;
    mode = "640";
    owner = "chrism";
    group = "users";
  };

  # nix.conf(5): netrc(5) file used for authenticated HTTP fetches.
  # Machine-wide, so root-context evals (systemd-run transient units,
  # sudo nixos-rebuild, activation) resolve private inputs too --
  # no more "build unprivileged, sudo only to activate" workaround.
  nix.settings.netrc-file = config.age.secrets."inferguild-github-key".path;
}
