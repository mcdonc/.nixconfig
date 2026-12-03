{ pkgs, ... }:

{
  # see https://chattingdarkly.org/@lhf@fosstodon.org/110661879831891580
  # replace with nh
  system.activationScripts.diff = {
    supportsDryActivation = true;
    text = ''
      ${pkgs.nvd}/bin/nvd --nix-bin-dir=${pkgs.nix}/bin diff \
           /run/current-system "$systemConfig"
    '';
  };

  programs.nh = {
    enable = true;
    flake = "/etc/nixos";
  };

  nix = {
    settings = {
      tarball-ttl = 300;
      auto-optimise-store = true;
      experimental-features = [
        "nix-command"
        "flakes"
      ]; # XXX26.11 list type enforced (string no longer coerced)
      max-jobs = "auto";
      cores = 0; # 0 = use all available cores
      trusted-users = [
        "root"
        "@wheel"
      ];
      # CUDA
      extra-trusted-substituters = [ "https://cache.flox.dev" ];
      extra-trusted-public-keys = [
        "flox-cache-public-1:7F4OyH7ZCnFhcze3fJdfyXYLQw/aV7GEed86nQ7IsOs="
      ];
      download-buffer-size = 268435456; # 256 MiB
    };
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 30d";
    };
  };

  nixpkgs.config.allowUnfree = true;

  environment.variables = {
    EDITOR = "emacs -nw";
    # try to allow qemu-aarch64 to use all available CPUs
    QEMU_CPU = "max";
  };

  i18n.defaultLocale = "en_US.UTF-8";

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "en_US.UTF-8";
    LC_IDENTIFICATION = "en_US.UTF-8";
    LC_MEASUREMENT = "en_US.UTF-8";
    LC_MONEY = "en_US.UTF-8";
    LC_NAME = "en_US.UTF-8";
    LC_NUMERIC = "en_US.UTF-8";
    LC_PAPER = "en_US.UTF-8";
    LC_TIME = "en_US.UTF-8";
  };

  # default shell for all users
  users.defaultUserShell = pkgs.zsh;
  programs.zsh.enable = true;

  programs.ssh = {
    pubkeyAcceptedKeyTypes = [
      "ssh-ed25519"
      "ssh-rsa"
    ];
    hostKeyAlgorithms = [
      "ssh-ed25519"
      "ssh-rsa"
    ];
    startAgent = true; # starts a systemd user service
  };

  # reload the default ssh identities (~/.ssh/id_rsa, id_ecdsa,
  # id_ed25519) whenever the agent starts, so a rebuild that
  # restarts ssh-agent.service mid-session cannot leave the
  # keyring empty (the login autostart only runs once per
  # session); the leading dash tolerates a failed prompt at
  # pre-graphical login, where ksshaskpass has no display yet
  systemd.user.services.ssh-agent = {
    serviceConfig.ExecStartPost = [
      "-${pkgs.openssh}/bin/ssh-add -q"
    ];
  };

  services.openssh = {
    enable = true;
    settings = {
      PasswordAuthentication = false;
      PermitRootLogin = "no";
    };
  };

  programs.htop.enable = true;
  programs.htop.settings = {
    show_program_path = 0;
    hide_kernel_threads = 1;
    hide_userland_threads = 1;
  };

  services.fwupd.enable = true;

  users.groups.nixconfig = { };

  # enable nix-ld for pip and uv and friends
  programs.nix-ld.enable = true;
  programs.nix-ld.libraries = with pkgs; [
    stdenv.cc.cc.lib
    zlib # numpy
  ];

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
  ];

  environment.etc."security/limits.conf".text = ''
    # set soft and hard nofile for all users
    * soft nofile 65536
    * hard nofile 1048576
  '';

}
