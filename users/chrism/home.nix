args@{
  pkgs,
  pkgs-emacs,
  lib,
  config,
  ...
}:

let

  # TRAMP's entry into msks workspaces (the "msks" tramp-method in
  # .emacs.d/init.el): reproduce the devenv shell's client presets
  # for the dev daemon of the main msks checkout, then run the
  # checkout's venv CLI. An Emacs daemon started from the graphical
  # session inherits none of these, so TRAMP cannot call `msks`
  # directly.
  msks-tramp = pkgs.writeShellScriptBin "msks-tramp" ''
    set -euo pipefail

    root=/home/chrism/projects/msks
    state=$root/.devenv/state/msksd

    if [ ! -s "$state/bootstrap-token" ]; then
      echo "msks-tramp: no daemon state under $state (start the dev daemon first)" >&2
      exit 1
    fi

    export MSKSC_TOKEN="$(<"$state/bootstrap-token")"
    export MSKSC_URL="https://127.0.0.1:$(<"$state/port")"
    export MSKSC_CAFILE="$state/msks-ca.pem"
    # Per-worktree client state (#251): the same roots the devenv
    # shell presets, so TRAMP sessions share the known_hosts cache
    # and minted identities with interactive msks sessions from the
    # checkout.
    export MSKSC_CACHE_DIR=$root/.devenv/state/msksc/cache
    export MSKSC_DATA_DIR=$root/.devenv/state/msksc/data

    exec "$root/.devenv/state/venv/bin/msks" "$@"
  '';

  remoterebuild = pkgs.writeShellScriptBin "remoterebuild" ''
    cd /etc/nixos
    verbose=""
    if [ "$1" = "-v" ]; then
      verbose="-L --verbose"
      shift
    fi
    fqdn="$1"
    target_hostname="''${fqdn%%.*}"
    target_arch=$(nix eval --raw ".#hostArchitectures.$target_hostname" 2>/dev/null)
    export CACHIX_AUTH_TOKEN=$(cat /run/agenix/mcdonc-unhappy-cachix-authtoken)
    rebuild_cmd=(nixos-rebuild switch --flake ".#$target_hostname" --target-host "chrism@$fqdn" --ask-sudo-password $verbose)
    if [ "$target_arch" = "aarch64-linux" ]; then
      cachix watch-exec mcdonc -- "''${rebuild_cmd[@]}"
    else
      "''${rebuild_cmd[@]}"
    fi
  '';

  swnix = pkgs.writeShellScriptBin "swnix" ''
    cd /etc/nixos
    export CACHIX_AUTH_TOKEN=$(cat /run/agenix/mcdonc-unhappy-cachix-authtoken)
    target_arch=$(nix eval --raw /etc/nixos#hostArchitectures.$(hostname) 2>/dev/null)
    # Run unprivileged and elevate (sudo) only for activation: the flake
    # has private inputs (inferguild) that need the access-tokens from
    # ~/.config/nix/nix.conf, which a root-context eval doesn't have
    # ("sudo nixos-rebuild" fetches as root -> HTTP 404 from GitHub).
    if [ "$target_arch" = "aarch64-linux" ]; then
      cachix watch-exec mcdonc -- nixos-rebuild switch --ask-sudo-password --verbose --show-trace
    else
      nixos-rebuild switch --ask-sudo-password --verbose --show-trace
    fi
  '';

  nhswnix = pkgs.writeShellScriptBin "nhswnix" ''
    export CACHIX_AUTH_TOKEN=$(cat /run/agenix/mcdonc-unhappy-cachix-authtoken)
    target_arch=$(nix eval --raw /etc/nixos#hostArchitectures.$(hostname) 2>/dev/null)
    if [ "$target_arch" = "aarch64-linux" ]; then
      cachix watch-exec mcdonc -- ${pkgs.nh}/bin/nh os switch /etc/nixos -- --show-trace
    else
      ${pkgs.nh}/bin/nh os switch /etc/nixos -- --show-trace
    fi
  '';

  # Rekey all agenix secrets with one passphrase entry (agenix -r prompts
  # per-file otherwise). Expect drives the interactive prompt.
  agenix-rekey = pkgs.writeScriptBin "agenix-rekey" ''
    #!${pkgs.expect}/bin/expect -f
    set timeout -1
    log_user 1
    stty -echo
    send_user "Enter passphrase for ssh key: "
    expect_user -re "(.*)\n"
    set passphrase $expect_out(1,string)
    stty echo
    send_user "\n"
    spawn agenix -r
    expect {
        -re {Enter passphrase for .*:} {
            send -- "$passphrase\r"
            exp_continue
        }
        -re {(?i)yes/no} {
            send -- "yes\r"
            exp_continue
        }
        eof
    }
    catch wait result
    exit [lindex $result 3]
  '';

  enfoldrebuild = pkgs.writeShellScriptBin "enfoldrebuild" ''
    cd $HOME/projects/enfold/nixos
    fqdn="enfold.repoze.org"
    nixos-rebuild switch --flake ".#''${fqdn%%.*}" \
      --target-host chrism@$fqdn --ask-sudo-password
  '';

  keithtemps = pkgs.writeShellScriptBin "keithtemps" ''
    sudo ${pkgs.ipmitool}/bin/ipmitool sdr type temperature
  '';

  whoosh = pkgs.writeShellScriptBin "whoosh" ''
    sudo systemctl stop idracfanctl.service && \
    sleep 30 && \
    sudo systemctl start idracfanctl.service
  '';

  nvfantemps = pkgs.writeShellScriptBin "nvfantemps" ''
    nvidia-smi --query-gpu=timestamp,utilization.gpu,fan.speed,temperature.gpu \
      --format=csv -l 10
  '';

  nixfmt80 = pkgs.writeShellScriptBin "nixfmt80" ''
    ${pkgs.nixfmt}/bin/nixfmt -w80 $@
  '';

  edit = pkgs.writeShellScriptBin "edit" ''
    if [[ "$XDG_SESSION_TYPE" == "tty" ]]; then
      exec emacsclient -c $@
    else
      exec emacsclient -n -c $@
    fi
  '';

  zshDotDir = config.users.users."chrism".home + "/.config/zsh";

  shellAliases = {
    fxdevenv = ''
      export FXDEV_CHDIR=\"$(pwd)\"; \
      cd ~/projects/fornax/fxdevenv; \
      devenv shell;
    '';
    ragenv = ''
      cd ~/projects/enfold/afsoc-rag && devenv shell
    '';
    oldreplnix = "nix repl '<nixpkgs>'";
    replnix = "${pkgs.nh}/bin/nh os repl /etc/nixos";
    bootnix = "sudo nixos-rebuild boot";
    rbnix = "sudo nixos-rebuild build --rollback";
    mountzfs = "sudo zfs load-key d/o; sudo zfs mount d/o";
    restartemacs = "systemctl --user restart emacs";
    kbrestart = "systemctl --user restart keybase";
    toconsole = "sudo setsid -f bash -c 'systemctl stop display-manager; sleep 1; chvt 2'";
    togui = "sudo systemctl isolate graphical.target";
    #ks = "loginctl terminate-session $XDG_SESSION_ID";
    open = "kioclient exec";
    sgrep = "rg -M 200 --hidden"; # dont display lines > 200 chars long
    ls = "ls --color=auto";
    ai = "shell-genie ask";
    diff = "${pkgs.colordiff}/bin/colordiff";
    disable-kvm = "sudo modprobe -r kvm-intel"; # for virtualbox
    cullimgs = ''docker rmi $(docker images --filter "dangling=true" -q)'';
    nix-generations = ''
      sudo nix-env -p /nix/var/nix/profiles/system --list-generations
    '';
    dadsupdate = ''ssh -t enfold.repoze.org "sudo systemctl restart dads; journalctl -f -u dads.service"'';
    ragupdate = ''ssh -t enfold.repoze.org "sudo systemctl restart rag; journalctl -f -u rag.service"'';
  };

  sessionVariables = { };

  graphicalimports = lib.optionals config.jawns.isworkstation [
    ./graphical.nix
  ];

  # use emacs-nox for headless systems, PGTK emacs for workstations.
  # PGTK renders natively under Wayland (no Xwayland round-trip), fixing
  # the screen corruption the old inhibit-double-buffering hack in
  # .emacs.d/init.el tried and failed to work around; the xft font-backend
  # forcing was dropped along with it (PGTK uses cairo/harfbuzz).
  # pkgs-emacs is pinned to prevent recompiles on every nix flake update
  emacsBase = if config.jawns.isworkstation then pkgs-emacs.emacs-pgtk else pkgs-emacs.emacs-nox;

  emacswithpackages = (pkgs-emacs.emacsPackagesFor emacsBase).emacsWithPackages (epkgs: [
    epkgs.dockerfile-mode
    epkgs.nix-mode
    epkgs.nixpkgs-fmt
    epkgs.flycheck
    epkgs.json-mode
    epkgs.python-mode
    epkgs.auto-complete
    epkgs.web-mode
    epkgs.smart-tabs-mode
    epkgs.whitespace-cleanup-mode
    epkgs.flycheck-pyflakes
    epkgs.flycheck-pos-tip
    epkgs.doom-modeline
    epkgs.all-the-icons
    epkgs.all-the-icons-dired
    epkgs.magit
    epkgs.markdown-mode
    epkgs.markdown-preview-mode
    epkgs.gptel
    pkgs-emacs.emacs-all-the-icons-fonts
    epkgs.yaml-mode
    epkgs.multiple-cursors
    epkgs.dts-mode
    epkgs.rust-mode
    epkgs.nickel-mode
    epkgs.editorconfig
    epkgs.terraform-mode
    # epkgs.lspce
    # epkgs.lsp-mode
    # epkgs.lsp-ui
    # epkgs.lsp-jedi
    epkgs.company
    epkgs.dart-mode
    epkgs.go-mode
    epkgs.adoc-mode
    epkgs.typescript-mode
    # epkgs.tsc # maybe required for typescript-mode
  ]);

in

{
  # not good enough to just add ../home.nix to imports, must eagerly import,
  # or config.jawns can't be found
  imports = [ (import ../home.nix args) ] ++ graphicalimports;

  # useGlobalPkgs defaults to false, so home-manager imports its own
  # nixpkgs; the system-level permittedInsecurePackages (see
  # hosts/roles/packages.nix) does not apply here. keybase-gui is
  # marked insecure (EOL vendored Electron 39.2.7).
  nixpkgs.config.permittedInsecurePackages = [
    "keybase-gui-6.6.3"
  ];

  home.stateVersion = "22.05";

  home.packages = with pkgs; [
    fd # fd is an unnamed dependency of fzf
    shell-genie
    nixpkgs-fmt # unnamed dependency of emacs package
    nixfmt80
    agenix-rekey
    keithtemps
    whoosh
    nvfantemps
    edit
    msks-tramp
    typescript # for tsc for emacs
    remoterebuild
    enfoldrebuild
    swnix
    nhswnix
  ];

  home.file."AGENTS.md" = {
    source = ./AGENTS.md;
  };

  services.gpg-agent = {
    enable = true;
    defaultCacheTtl = 1800;
    enableSshSupport = false;
  };

  xdg.configFile."black".text = ''
    [tool.black]
    line-length = 80
  '';

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    settings = {
      "*" = {
        ForwardAgent = false;
        AddKeysToAgent = "yes";
        Compression = false;
        ServerAliveInterval = 0;
        ServerAliveCountMax = 3;
        HashKnownHosts = false;
        UserKnownHostsFile = "~/.ssh/known_hosts";
        ControlMaster = "no";
        ControlPath = "~/.ssh/master-%r@%n:%p";
        ControlPersist = "no";
      };
      "192.168.1.*".ForwardAgent = true;
      # msks workspaces (docs/networking.md alias workflow): ssh,
      # rsync, git, and VS Code Remote-SSH against `msks-<workspace>`;
      # the ProxyCommand opens the daemon's authenticated forward, so
      # run ssh where the msks client and its MSKSC_* environment live
      # (a devenv shell presets them). ForwardAgent carries the host
      # agent into every session. The identity is the operator's own
      # key (#497: the daemon holds no workspace private halves; the
      # private material is never a file in the cache) — the private
      # half of pubkey_file in the msks client config, seeded into
      # each workspace's authorized_keys at first boot. No User line:
      # ssh's default local username is the workspace's recorded
      # login user (#248 — the creating operator's own name); `ssh -l
      # root` is the recovery login (#500).
      "msks-*" = {
        ForwardAgent = true;
        ProxyCommand = "sh -c 'exec msks forward \"\${1#msks-}\" 22' _ %h";
        UserKnownHostsFile = "~/.cache/msks/%h/known_hosts";
        StrictHostKeyChecking = "accept-new";
        IdentityFile = "~/.ssh/id_ed25519";
        IdentitiesOnly = true;
        ControlMaster = "auto";
        ControlPath = "~/.cache/msks/%h.ctl";
        ControlPersist = "10m";
      };
      "quisling.local".ForwardAgent = true;
      "quisling".ForwardAgent = true;
      "lock802".ForwardAgent = true;
      "clonelock802".ForwardAgent = true;
      "keithmoon".ForwardAgent = true;
      "optinix.".ForwardAgent = true;
      "arctor.repoze.org".ForwardAgent = true;
      "enfold.repoze.org".ForwardAgent = true;
      "thinknix*".ForwardAgent = true;
      "nixcentre".ForwardAgent = true;
      "bouncer.repoze.org".ForwardAgent = true;
      "lock802.repoze.org".ForwardAgent = true;
      "optinix".ForwardAgent = true;
      "win10".User = "user";
      "bizon".ForwardAgent = true;
      "enfold-mac-studio.repoze.org" = {
        Port = 19911;
        ForwardAgent = true;
      };
      "biggysmalls" = {
        ForwardAgent = true;
        User = "ec2-user";
      };
      "smallysmalls" = {
        ForwardAgent = true;
        User = "ec2-user";
      };
      "demo.toughserv.com" = {
        ForwardAgent = true;
        User = "amia";
      };
      "apex.firewall" = {
        HostName = "apex.firewall";
        ProxyJump = "bouncer.palladion.com";
        ForwardAgent = true;
        ServerAliveInterval = 60;
        LocalForward = [
          # windresource
          "56526 apex-gis.ace.apexcleanenergy.com:56526"
          # 8760, techdash, gisproject
          "1433 ace-ra-sql1.ace.apexcleanenergy.com:1433"
          # mongo
          "27017 ace-web-test.ace.apexcleanenergy.com:27017"
        ];
      };
      "15.200.113.205" = {
        User = "ec2-user";
        IdentityFile = "~/.ssh/id_ecdsa_enfold";
        ForwardAgent = true;
        ServerAliveInterval = 60;
        ServerAliveCountMax = 3;
        HostKeyAlgorithms = "+ecdsa-sha2-nistp256";
        PubkeyAcceptedAlgorithms = "+ecdsa-sha2-nistp521";
        StrictHostKeyChecking = "no";
        AddKeysToAgent = "yes";
      };
    };
  };

  # bare emacs
  programs.emacs.enable = true;
  programs.emacs.package = emacswithpackages;

  # emacsclient
  services.emacs.enable = true;
  services.emacs.package = emacswithpackages;

  home.file.".emacs.d" = {
    source = ./.emacs.d;
    recursive = true;
  };

  home.file.".p10k.zsh" = {
    source = ./.p10k-fornax.zsh;
    executable = true;
  };

  home.file.".p10k-theme.zsh" = {
    source = "${pkgs.zsh-powerlevel10k}/share/zsh-powerlevel10k/powerlevel10k.zsh-theme";
    executable = true;
  };

  programs.gitui.enable = true;

  programs.dircolors.enable = true;

  programs.fzf.enable = true;
  programs.fzf.enableZshIntegration = true;

  programs.bash = {
    enable = true;
    shellAliases = shellAliases;
    sessionVariables = sessionVariables;
    enableCompletion = true;
    # ensure ~/.local/bin (pip install --user, rustup, etc.) is on PATH
    initExtra = ''
      export PATH="$HOME/.local/bin:$PATH"
    '';
  };

  programs.zsh = {
    enable = true;
    shellAliases = shellAliases;
    sessionVariables = sessionVariables;
    enableCompletion = true;

    dotDir = zshDotDir; # config.home.homeDirectory + "/ " + zshDotDir;
    autosuggestion.enable = true;

    # Don't write every command to $HISTFILE in real time (the default
    # SHARE_HISTORY); instead append this session's new commands to the
    # file once, on shell exit. Other sessions' commands are only picked
    # up when a new shell starts.
    history = {
      share = false;
      append = true;
    };

    # speed up zsh start time, see
    # https://medium.com/@dannysmith/little-thing-2-speeding-up-zsh-f1860390f92
    # (needs extended_glob)
    completionInit = ''
      # On slow systems, checking the cached .zcompdump file to see if it must
      # be regenerated adds a noticable delay to zsh startup.  This little
      # hack restricts it to once a day.  It should be pasted into your own
      # completion file.
      #
      # The globbing is a little complicated here:
      # - '#q' is an explicit glob qualifier that makes globbing work within
      #   zsh's [[ ]] construct.
      # - 'N' makes the glob pattern evaluate to nothing when it doesn't match
      #   (rather than throw a globbing error)
      # - '.' matches "regular files"
      # - 'mh+24' matches files (or directories or whatever) that are older
      #   than 24 hours.
      setopt extended_glob
      autoload -Uz compinit
      export ZDOTDIR=${zshDotDir}
      if [[ -n ${zshDotDir}/.zcompdump(#qN.mh+24) ]]; then
        compinit -u;
      else
        compinit -u -C;
      fi;
    '';

    #initExtraFirst = ''
    #  zmodload zsh/zprof
    #'';

    initContent = ''
      # ensure ~/.local/bin (pip install --user, rustup, etc.) is on PATH
      export PATH="$HOME/.local/bin:$PATH"

      # be more bashy
      setopt interactive_comments bashautolist nobeep nomenucomplete \
             noautolist extended_glob

      source ~/.p10k.zsh
      source ~/.p10k-theme.zsh

      ## Keybindings section
      bindkey -e
      bindkey '^I' fzf-completion                         # anything**<TAB>
      bindkey '^[[7~' beginning-of-line                   # Home key
      bindkey '^[[H' beginning-of-line                    # Home key
      # [Home] - Go to beginning of line
      if [[ "''${terminfo[khome]}" != "" ]]; then
      bindkey "''${terminfo[khome]}" beginning-of-line
      fi
      bindkey '^[[8~' end-of-line                         # End key
      bindkey '^[[F' end-of-line                          # End key
      # [End] - Go to end of line
      if [[ "''${terminfo[kend]}" != "" ]]; then
      bindkey "''${terminfo[kend]}" end-of-line
      fi
      bindkey '^[[2~' overwrite-mode                      # Insert key
      bindkey '^[[3~' delete-char                         # Delete key
      bindkey '^[[C'  forward-char                        # Right key
      bindkey '^[[D'  backward-char                       # Left key
      bindkey '^[[5~' history-beginning-search-backward   # Page up key
      bindkey '^[[6~' history-beginning-search-forward    # Page down key
      # Navigate words with ctrl+arrow keys
      bindkey '^[Oc' forward-word
      bindkey '^[Od' backward-word
      bindkey '^[[1;5D' backward-word
      bindkey '^[[1;5C' forward-word
      # delete previous word with ctrl+backspace
      bindkey '^H' backward-kill-word

      findup () {
        # uses zsh extended globbing, https://unix.stackexchange.com/a/64164
        echo (../)#$1(:a)
      }

      ${pkgs.any-nix-shell}/bin/any-nix-shell zsh --info-right | source /dev/stdin
      # authtoken_file=/run/agenix/enfold-cachix-authtoken
      # if [ -f $authtoken_file ]; then
      #    export CACHIX_AUTH_TOKEN="$(cat "$authtoken_file"|xargs)"
      # fi
      #zprof

      ulimit -n 65536
    '';
    plugins = [
      {
        name = "fast-syntax-highlighting";
        src = "${pkgs.zsh-fast-syntax-highlighting}/share/zsh/site-functions";
      }
    ];
  };

  # add this to ~/.gitconfig if this doesn't work
  # [credential]
  #   helper =
  #   helper = /nix/store/m0mgy49ffnkdmqfrjx3z5s6dk66prq8q-git-credential-manager-2.6.1/bin/git-credential-manager
  # [credential "https://dev.azure.com"]
  #   useHttpPath = true
  # [include]
  #   path = /home/chrism/.config/git/config

  programs.git = {
    enable = true;
    signing.format = "openpgp";
    settings = {
      user.name = "Chris McDonough";
      user.email = "chrism@plope.com";
      pull.rebase = "true";
      # diff.guitool = "meld";
      # difftool.meld.path = "${pkgs.meld}/bin/meld";
      # difftool.prompt = "false";
      # merge.tool = "meld";
      # mergetool.meld.path = "${pkgs.meld}/bin/meld";
      safe.directory = [ "/etc/nixos" ];
      credential.helper = "${pkgs.git-credential-manager}/bin/git-credential-manager";
      "credential \"https://dev.azure.com\"".useHttpPath = "true";
    };
  };

}
