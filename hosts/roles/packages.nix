{
  pkgs,
  pkgs-2511, 
  pkgs-py36,
  pkgs-py37,
  pkgs-py39,
  pkgs-signal-7561,
  pkgs-unstable,
  pkgs-claude-code,
  inputs,
  config,
  ...
}:

let
  # prefer over using hardware.nvidia.prime.offload.enableOffloadCmd = true;
  # because that is only true when offload mode is turned on (see
  # pseries.nix where it's turned off for isolation from nixos-hardware
  # upstream changes)
  nvidia-offload = pkgs.writeShellScriptBin "nvidia-offload" ''
    export __NV_PRIME_RENDER_OFFLOAD=1
    export __NV_PRIME_RENDER_OFFLOAD_PROVIDER=NVIDIA-G0
    export __GLX_VENDOR_LIBRARY_NAME=nvidia
    export __VK_LAYER_NV_optimus=NVIDIA_only
    exec "$@"
  '';

  start-virsh = pkgs.writeShellScriptBin "start-virsh" ''
    sudo virsh net-list --all
    sudo virsh net-autostart default
    sudo virsh net-start default
  '';

  nixos-repl = pkgs.writeScriptBin "nixos-repl" ''
    #!/usr/bin/env ${pkgs.expect}/bin/expect
    set timeout 120
    spawn -noecho nix --extra-experimental-features repl nixpkgs
    expect "nix-repl> " {
      send ":a builtins\n"
      send "pkgs = legacyPackages.${pkgs.stdenv.hostPlatform.system}\n"
      interact
    }
  '';

  findnixstorelinks = pkgs.writers.writePython3Bin "findnixstorelinks" { } (
    builtins.readFile ./bin/findnixstorelinks.py
  );

  python314WithPackages = (
    pkgs.python314.withPackages (
      p: with p; [
        pyserial # for pico-w-go in vscode
        pyflakes # for emacs
        flake8 # for emacs/vscode
        docutils # for vscode
        pygments # for vscode
        black # for cmdline and vscode
        tox
        build # for pypa build package
        twine # for uploading to PyPI
        python-lsp-server # for emacs lsp
        pyyaml # for runcontainer
        meshcore
      ]
    )
  );

  syspython = pkgs.writeScriptBin "syspython" ''
    exec ${python314WithPackages}/bin/python $@
  '';

in
{
  nixpkgs.config.permittedInsecurePackages = [
    # unmaintained python
    "python-2.7.18.8"
    "python-2.7.18.12"
    "electron-39.8.10"
    "jitsi-meet-1.0.8792"
  ];

  environment.systemPackages =
    with pkgs;
    [
      age
      aha
      alsa-utils
      any-nix-shell
      ansi2html
      asciiquarium
      backblaze-b2
      banner
      bastet # tetris
      bat
      beep
      bintools # "strings"
      bottom
      btop
      cachix
      pkgs-claude-code.claude-code
      devenv
      github-copilot-cli
      cntr # for build debugging
      cowsay
      curl
      dig
      dua
      duf
      dysk
      envsubst
      ethtool
      expect
      fd
      file
      findnixstorelinks
      fio
      fortune
      gh
      gnumake
      gnutar
      go
      gzip
      html-tidy
      inetutils # for telnet
      inotify-tools
      inputs.agenix.packages."${pkgs.stdenv.hostPlatform.system}".default
      iperf
      isd
      jq
      just
      killall
      pkgs-2511.lha # XXX26.05 broken in nixpkgs 26.05 (C compile errors with newer GCC, waiting for https://github.com/NixOS/nixpkgs/pull/516861)
      loccount
      lolcat
      lsof
      mailutils # for checking zed reports
      mbuffer
      mc
      minicom
      moon-buggy
      ncdu
      netcat
      net-tools
      nh
      nix-du
      nix-index # for nix-locate
      nix-output-monitor
      nix-tree
      nixfmt
      nixos-repl
      nodejs
      nmap
      openssl
      opentofu
      openvpn
      inputs.patchmill.packages.x86_64-linux.patchmill
      pbzip2
      pciutils
      pokete
      pre-commit
      progress
      pv
      python314WithPackages # order intentional; python314 will be first
      rig
      ripgrep
      shellcheck
      speedtest-cli
      swaks
      syspython
      tea
      tldr
      tmux
      tcpdump
      tree
      unzip
      usbutils
      util-linux # wipefs
      uv
      wakeonlan
      wget
      wol
      xz
      yubikey-manager
      zstd
    ]
    ++ lib.optionals (!config.jawns.isworkstation) [
      vim
    ]
    ++ lib.optionals config.jawns.isworkstation [
      # for testing ARC
      # kind # kubernetes
      # kubernetes-helm
      # kubectl

      #distrho
      #glaxnimate # for kdenlive
      #helm
      #kaffeine
      #kdiff3
      #lsp-plugins # (too many plugins)
      #pkgs-olive.olive-editor # 0.1.2
      #quickgui
      #thonny
      #vcv-rack # (uncached)
      #zenity # undeclared dep of quickgui

      pkgs-py36.python36
      pkgs-py37.python37
      pkgs-py39.python38
      pkgs-py39.python39
      pkgs-2511.python310 # XXX26.05 removed in nixpkgs 26.05
      pkgs-2511.python311 # XXX26.05 broken in nixpkgs 26.05 (sphinx/docutils crash building docs)
      pkgs-2511.python312 # XXX26.05 broken in nixpkgs 26.05 (same sphinx/docutils doc build crash)
      pypy3
      # python27 # XXX26.11 removed from nixpkgs (Python 2 EOL)
      # obs; plugin wrap retired with obs-backgroundremoval, plain package is
      # fine (overlay in flake.nix adds cudaSupport for NVENC)
      obs-studio

      agebox
      airspy
      alsa-scarlett-gui
      alsa-utils # aplay
      antigravity-ide # XXX26.11 renamed from antigravity
      appimage-run
      ardour
      argyllcms
      audacity
      audiowaveform
      baobab
      bitwarden-desktop
      calf
      cheese
      clinfo
      cutecom
      discord
      distrobox
      dive # docker
      dsdcc # for gprx dmr decoding 
      dtc # milkv
      dupe-krill
      pkgs-2511.dupeguru # XXX26.05 broken in nixpkgs 26.05 (sphinx 9.1 doesn't support python 3.11)
      element-desktop
      pkgs-2511.fast-cli # XXX26.05 removed in nixpkgs 26.05 (unmaintainable)
      fastfetch
      fdupes
      ffmpeg-full
      firefox
      freepats
      geekbench
      geteltorito
      ghostty
      gimp
      gitg
      github-desktop
      gitkraken
      gnome-boxes
      gnome-disk-utility
      gnome-firmware
      gnome-multi-writer
      gnupg
      google-chrome
      gparted
      gptfdisk # "sgdisk"
      gqrx
      graphviz
      gsmartcontrol
      gucharmap
      guitarix
      gxplugins-lv2
      hackrf
      handbrake
      hplip
      hydrogen
      imagemagick
      ipmitool
      kdePackages.breeze-gtk
      kdePackages.kdeconnect-kde
      kdePackages.kdenlive
      kdePackages.kmag
      kdePackages.konversation
      kdePackages.krdc
      lazydocker
      lazygit
      libreoffice
      lm_sensors
      localsend
      #manim # disabled: build fails - test_ImageMobject/test_ImageInterpolation "ValueError: Invalid mode for data type" with manim 0.20.1
      meld
      #python314Packages.meshcore
      #meshtastic
      mullvad-vpn
      #(mpv.override { youtubeSupport = false; }) # no deno dep
      mpv
      networkmanager-openvpn
      nickel
      nil # for nix emacs lsp-mode
      nrsc5
      nvidia-offload
      # full = all vendors (nvidia hosts + keithmoon's R9700/RDNA4)
      nvtopPackages.full
      obsidian
      odin2
      opencode
      #olive-editor # 0.2 # a dep has cmake problems in 25.11
      pico-sdk
      pinentry-tty # dep of gpg
      #pkgs.vscode-fhs # 1.144.0 fails patchPhase: @vscode/ripgrep/bin/rg missing
      psmisc
      powertop
      proton-vpn
      qjackctl
      qjournalctl
      quickemu
      remmina
      rhythmbox
      rnnoise-plugin
      rpi-imager
      rshell
      rst2pdf
      ruby
      rust-analyzer # for rust emacs lsp-mode
      s-tui
      s3cmd
      sanoid
      screenkey
      sdcc
      sdrangel
      setbfree
      sfizz
      signal-desktop
      slack
      smartmontools
      soapyairspy
      socat # for gprx dmr decoding
      sox # for play
      speech-denoiser
      speedtest-cli
      spice-gtk
      sqlite
      start-virsh
      stress-ng
      tap-plugins
      thermald
      thinkfan
      usbimager
      vim-full
      virt-manager
      virt-viewer # for remote-viewer
      vlc
      wireshark
      x42-avldrums
      x42-plugins
      xcalib
      xclip # unnamed dep of opencode
      wl-clipboard # wl-copy/wl-paste, wayland counterpart of xclip
      xdotool
      xev
      xkbcomp
      xmodmap
      yt-dlp
      zam-plugins
      zgrviewer
      zoom-us
      zynaddsubfx
    ];
}
