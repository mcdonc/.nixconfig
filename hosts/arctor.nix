{
  lib,
  pkgs,
  inputs,
  config,
  ...
}:

{
  imports = [
    "${inputs.nixpkgs}/nixos/modules/virtualisation/digital-ocean-config.nix"
    inputs.nixos-generators.nixosModules.all-formats
    inputs.mailserver.nixosModules.default
    ../users/chrism
    ../users/tseaver
    ./roles/minimal.nix
    ./roles/inferguild-auth.nix
    ./roles/lock802/doorserver.nix
    ./roles/journalwatch.nix
    ./roles/sudorelax.nix
    inputs.inferguild.nixosModules.guildhall
  ];

  networking.firewall.enable = true;
  networking.firewall.allowedTCPPorts = [
    22
    80
    443
  ];
  # for klangk
  networking.firewall.allowedTCPPortRanges = [
    { from = 9000; to = 9500; }
  ];
  # Allow Docker containers to reach Klangk nginx (bridge endpoint)
  networking.firewall.interfaces.docker0.allowedTCPPorts = [ 8995 ];
  networking.firewall.logRefusedConnections = false;
  # NixOS 26.11 changed the checkReversePath default to "loose"; pin the
  # stricter filtering this public-facing host ran before the upgrade.
  networking.firewall.checkReversePath = "strict";

  services.fail2ban.enable = true;
  services.fail2ban.maxretry = 5;
  services.fail2ban.extraPackages = [ pkgs.ipset ];
  services.fail2ban.banaction = "iptables-ipset-proto6-allports";
  services.fail2ban.jails = {
    "postfix-bruteforce" = ''
      enabled = true
      filter = postfix-bruteforce
      findtime = 600
      maxretry = 3
    '';
    "postfix-unresolving" = ''
      enabled = true
      filter = postfix-unresolving
      findtime = 600
      maxretry = 3
    '';
  };

  environment.etc."fail2ban/filter.d/postfix-bruteforce.conf".text = ''
    [Definition]
    failregex = warning: [\w\.\-]+\[<HOST>\]: SASL LOGIN authentication failed.*$
    journalmatch = _SYSTEMD_UNIT=postfix.service
  '';
  environment.etc."fail2ban/filter.d/postfix-unresolving.conf".text = ''
    [Definition]
    failregex = warning: hostname [\w\.\-]+ does not resolve to address <HOST>
    journalmatch = _SYSTEMD_UNIT=postfix.service
  '';

  services.doorserver.enable = true;
  services.doorserver.wssecret-file = config.age.secrets."wssecret".path;
  services.doorserver.doors-file = config.age.secrets."doors".path;
  services.doorserver.passwords-file = config.age.secrets."passwords".path;

  age.secrets."passwords" = {
    file = ../secrets/passwords.age;
    mode = "600";
  };
  age.secrets."doors" = {
    file = ../secrets/doors.age;
    mode = "600";
  };
  age.secrets."wssecret" = {
    file = ../secrets/wssecret.age;
    mode = "600";
  };
  age.secrets."chris-mail-password-bcrypt" = {
    file = ../secrets/chris-mail-password-bcrypt.age;
    mode = "600";
    owner = "postfix";
    group = "postfix";
  };
  networking.hostId = "bd246190";
  networking.hostName = "arctor";
  system.stateVersion = "25.05";

  virtualisation.docker.enable = true;

  # inferguild guildhall: the OpenAI-compatible surface, ledger, and
  # release channel, served under the /guildhall/ path prefix of the
  # arctor.repoze.org vhost below. The hall's own paths stay
  # root-relative (/v1/*, /node, /link/*, /beadle.sh, /release/*,
  # /account*); the proxyPass trailing slash strips the prefix, and
  # linkBase carries the prefix so the hall's own generated links
  # (join approvals, the stamped installer) point back through it.
  # nginx fronts it; the listener stays on loopback, so the firewall
  # needs no new port. The catalog rides in the flake input: the hall
  # watches the file and re-signs on change, and an edit means a
  # rebuild. catalog.pem is the guild signing key (its public half is
  # keys/guild-engine-signing.pub in the inferguild repo and the CI
  # secret): with -release-dir the same key verifies the staged
  # release set — one guild key, one trust root.
  services.guildhall = {
    enable = true;
    # The flake's git-stamped build, not the module's default. This
    # is also the binary environment.systemPackages puts on the
    # PATH below, so the operator's CLI always matches the daemon.
    package = inputs.inferguild.packages.${pkgs.system}.guildhall;
    listenAddress = "127.0.0.1:8093";
    linkBase = "https://arctor.repoze.org/guildhall";
    catalogKeyFile = "/var/lib/guildhall/catalog.pem";
    # The Book of Rates lives in the state dir since #239 (#195's
    # landing): the module seeds /var/lib/guildhall/catalog.json
    # once — here from the pre-#239 flake's last published catalog
    # (version 6, five models), copied out of the old store path
    # before it could be collected — and the founder's approved
    # merges write it from then on.
    catalogSeedFile = "/var/lib/guildhall/catalog-seed.json";
    # The pre-#232 file stores, seeded into the ledger once at boot (#232):
    # the member token, the API keys, and the node token move into the
    # ledger's credential tables on the next boot, then the files are
    # deploy-time artifacts only. The seed lands once (credstore_seeds
    # marker), so a later revoke never resurrects.
    memberTokensFile = "/var/lib/guildhall/member-tokens.json";
    apiKeysFile = "/var/lib/guildhall/api-keys.json";
    nodeTokensFile = "/var/lib/guildhall/tokens.json";
    # Spend-into-debt floor for members without a floors row (#34):
    # -100k groats of headroom before a request is refused.
    floor = -100000;
    # The operator accounts (#174): they join the service group,
    # and the state dir renders 2770 for it — chrism mints keys and
    # tokens against the stores without sudo. The prestart keeps
    # the stores 0660 and the locks 0666 every boot.
    operatorUsers = [ "chrism" ];

    # The founder's prerogative (#117): chrism's invitation drafts
    # self-execute. The code mints at once, and no second signature
    # is needed. The guild is one member deep; the invite goes out
    # without a cosign.
    founder = "chrism";

    # Invite mail sends through the box's own postfix (#121's relay)
    # over loopback. The mail transport skips the STARTTLS
    # certificate check for loopback relays (#322), so the dial host
    # does not have to match the arctor.repoze.org certificate.
    # Loopback is also the path rspamd trusts. A 127.0.0.1
    # submission earns LOCAL_OUTBOUND and is DKIM-signed, scoring
    # about 1 and landing in the inbox. The box's public hostname is
    # treated as a remote submission: unsigned, penalized by
    # Spamhaus PBL, and the spam folder takes it. The mint emails
    # the invitee the signup URL; without this pair the mint waits
    # for hand-delivery.
    smtpAddress = "127.0.0.1:25";
    # The From domain is repoze.org, not the box's arctor.repoze.org
    # hostname. rspamd's DKIM signer is configured for repoze.org only
    # (try_fallback and use_esld are off), so a From on the subdomain
    # leaves the mail unsigned and the spam folder takes it.
    smtpFrom = "guildhall@repoze.org";

    # The doorbell (#121): queued blessings and member verdicts (#126)
    # mail the founder — the flags default empty ("mail off,
    # hand-delivery"), which is why the qwen4 proposal sat silent in
    # the queue on 2026-12-21. Postfix runs on this box, so the
    # default loopback relay (127.0.0.1:25) delivers.
    notifyEmail = "chrism@plope.com";
    notifyFrom = "guildhall@repoze.org";

    # The release set from the closure (#168): built from the same
    # flake pin as the daemon, so a lock bump moves both together
    # and no hand-staged dir can drift the format. The served
    # tarballs hold only the guild binary per platform — the
    # hall-stamped installer fetches and verifies them against the
    # set's checksums.
    releaseDir = "${inputs.inferguild.packages.${pkgs.system}.releaseSet}";
  };

  # The guildhall CLI on the operator's PATH: key and token issuance
  # run by hand against the state-dir stores
  # (`guildhall key issue --member chrism --keys /var/lib/guildhall/member-keys.json`).
  environment.systemPackages = [
    inputs.inferguild.packages.${pkgs.system}.guildhall
  ];

  # rspamd's greylist soft-rejects first-time senders and asks the
  # MTA to retry. The hall's sender does not retry (#323), so a
  # greylisted invite mail is lost. Whitelist the hall's own
  # submissions: today the public-hostname relay path (mail sent to
  # arctor.repoze.org:25 arrives from 104.131.17.217), and the
  # loopback path #322 restores. The file is a radix map: one IP or
  # subnet per line.
  services.rspamd.locals."greylist.conf".text = ''
    whitelisted_ip = [
      "${pkgs.writeText "greylist-whitelist-ip.inc" ''
        104.131.17.217
        127.0.0.0/8
        ::1
      ''}"
    ];
  '';

  # repoze.org moved from Gandi to Namecheap (2026-12). Namecheap has no
  # ACME-usable DNS API and lego has no namecheap provider, so the old
  # gandiv5 DNS-01 setup can no longer answer challenges. All repoze.org
  # names already resolve to this host and port 80 is reachable, so those
  # certs now use HTTP-01 (the default; no acmeRoot = null, no dnsProvider).
  # klangk.org was already HTTP-01 and is unaffected.
  security.acme = {
    acceptTerms = true;
    defaults.email = "chrism@plope.com";
  };

  services.nginx = {
    enable = true;
    virtualHosts."arctor.repoze.org" = {
      addSSL = true;
      enableACME = true;
      locations."/" = {
        root = "/srv/static";
        extraConfig = ''
          autoindex on;
          autoindex_exact_size off;
          autoindex_localtime on;
        '';
      };
      locations."/meshextend" = {
        return = "301 /meshextend/";
      };
      locations."/meshextend/" = {
        proxyPass = "http://localhost:8079/";
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Real-IP $remote_addr;
        '';
      };
      locations."/klangk" = {
        return = "301 /klangk/";
      };
      # Hosted app proxy: nginx proxies directly to container port
      locations."~ ^/klangk/hosted/[^/]+/(\\d+)/(.*)" = {
        extraConfig = ''
          proxy_pass http://127.0.0.1:$1/$2$is_args$args;
          proxy_set_header Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_http_version 1.1;
        '';
      };
      locations."/klangk/" = {
        proxyPass = "http://localhost:8997/";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Forwarded-Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-Prefix /klangk;
          proxy_set_header Accept-Encoding "";

          # Rewrite base href for subpath hosting
          sub_filter '<base href="/" />' '<base href="/klangk/" />';
          sub_filter_once on;
          sub_filter_types text/html;
        '';
      };
      locations."/soliplex" = {
        return = "301 /soliplex/";
      };
      locations."/soliplex/" = {
        proxyPass = "http://localhost:8555/";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Forwarded-Host $host;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-Prefix /soliplex;
          proxy_set_header Accept-Encoding "";

          # Rewrite base href for subpath hosting
          sub_filter '<base href="/" />' '<base href="/soliplex/" />';
          sub_filter_once on;
          sub_filter_types text/html;
        '';
      };
      locations."/openai-proxy/" = {
        proxyPass = "https://ollama.com/v1/";
        extraConfig = ''
          proxy_set_header Host ollama.com;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_ssl_server_name on;

          # CORS headers
          add_header Access-Control-Allow-Origin "*" always;
          add_header Access-Control-Allow-Methods "GET, POST, OPTIONS" always;
          add_header Access-Control-Allow-Headers "Authorization, Content-Type" always;

          # Handle preflight requests
          if ($request_method = OPTIONS) {
            return 204;
          }
        '';
      };
      # inferguild guildhall (loopback 8093), under /guildhall/. The
      # trailing slash on proxyPass strips the prefix; the hall sees
      # its own root-relative paths. proxyWebsockets covers the
      # beadle's /guildhall/node socket; proxy_buffering off keeps
      # streaming chat completions streaming.
      locations."/guildhall" = {
        return = "301 /guildhall/";
      };
      locations."/guildhall/" = {
        proxyPass = "http://127.0.0.1:8093/";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_buffering off;
        '';
      };
    };
    virtualHosts."repoze.org" = {
      addSSL = true;
      enableACME = true;
      locations."/" = {
        root = "/srv/static/repoze";
        extraConfig = ''
          autoindex on;
          autoindex_exact_size off;
          autoindex_localtime on;
        '';
      };
    };
    virtualHosts."lock802.repoze.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        proxyPass = "http://127.0.0.1:6544/";
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-Host $host:$server_port;
          proxy_set_header X-Forwarded-Port $server_port;
        '';
      };
    };
    virtualHosts."lock802ws.repoze.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        proxyPass = "http://localhost:8001"; # worked under apache with ws://
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Real-IP $remote_addr;
          proxy_set_header X-Forwarded-Host $host:$server_port;
          proxy_set_header X-Forwarded-Port $server_port;
        '';
      };
    };

    virtualHosts."klangk.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        root = "/srv/klangk/website";
      };
    };

  };

  systemd.services.nginx.serviceConfig.ProtectHome = lib.mkForce false;
  # Allow nginx to traverse /home/chrism for serving klangk.org
  systemd.tmpfiles.rules = [
    "d /home/chrism 0701 chrism users -"
  ];

  users.users.nginx.extraGroups = [ "acme" ];
  users.users.chrism.extraGroups = [ "postdrop" ];  # for sendmail maildrop queue (klangk email verification)

  # nixos-mailserver's 26.11 branch asserts a caching, DNSSEC-validating
  # local resolver; unbound is one of the options it recommends.
  services.unbound.enable = true;

  mailserver =
    let
      passfile = config.age.secrets."chris-mail-password-bcrypt".path;
    in
    {
      enable = true;
      stateVersion = 3;
      openFirewall = true;
      fqdn = "arctor.repoze.org";
      domains = [ "repoze.org" ];
      # 26.11 branch: the flat enable* toggles became mailserver.listeners.*
      # (imap=143/StartTLS, imaps=993, submission=587, submissions=465).
      listeners = {
        imap.enable = false;
        imaps.enable = false;
        submission.enable = true;
        submissions.enable = true;
      };

      # To create the password hashes, use
      # nix-shell -p mkpasswd --run 'mkpasswd -sm bcrypt'

      accounts = {
        "chrism@repoze.org" = {
          hashedPasswordFile = passfile;
          # aliases = [ "@repoze.org" ]
          catchAll = [
            "repoze.org" # receive all mails destined for repoze.org
          ];
        };
      };

      forwards = {
        "chrism@repoze.org" = "chrism@plope.com";
      };

      x509.useACMEHost = "arctor.repoze.org"; # managed by services.nginx above
    };

  # setting this to false also stops postfix from running
  services.dovecot2.enable = lib.mkForce true;

  services.postfix.extraAliases = ''
    default: root
    root: chrism@repoze.org
  '';

  services.postfix.canonical = ''
    /^(.*[^@]+)@(arctor|arctor\.repoze\.org)$/    ''${1}@repoze.org
    /^(.*[^@]+)@([^.@]+(\.localdomain)?)$/        ''${1}@repoze.org
  '';

  services.postfix.submissionOptions = {
    smtpd_sender_restrictions = lib.mkForce "permit_sasl_authenticated,reject";
    smtpd_sender_login_maps = lib.mkForce "";
  };

  services.postfix.settings.main = {
    smtpd_sasl_security_options = lib.mkForce "noanonymous";
    recipient_canonical_maps = "regexp:/etc/postfix/canonical";
    sender_canonical_maps = "regexp:/etc/postfix/canonical";
    smtpd_recipient_restrictions = lib.mkForce ''
      permit_mynetworks, permit_sasl_authenticated, reject
    '';
    smtpd_sender_restrictions = lib.mkForce ''
      permit_mynetworks, permit_sasl_authenticated, reject
    '';
  };

  #https://bkiran.com/blog/using-nginx-in-nixos

  # postfix # XXX ask tres
  # redis # XXX ask tres
  # containerd # climo container images need to be migrated

  # rpi: https://blog.janissary.xyz/posts/nixos-install-custom-image

  systemd.services.meshextend-web = {
    description = "Meshextend Web Server";
    after = [ "network.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.devenv}/bin/devenv processes up";
      Environment = "DEVENV_TUI=false";
      User = "chrism";
      Group = "users";
      WorkingDirectory = "/home/chrism/meshextend-web";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # Disabled (2026-08): not autostarted; manually startable via
  # `systemctl start soliplex`. The nginx /soliplex route below stays
  # in place and 502s while the service is down.
  systemd.services.soliplex = {
    description = "Soliplex";
    after = [ "network.target" ];
    wantedBy = [ ];
    serviceConfig = {
      ExecStart = "${pkgs.devenv}/bin/devenv processes up";
      Environment = "DEVENV_TUI=false";
      User = "chrism";
      Group = "users";
      WorkingDirectory = "/home/chrism/soliplex/devenv";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };

  # Disabled (2026-08): not autostarted; manually startable via
  # `systemctl start klangk`. The nginx /klangk routes below stay in
  # place and 502 while the service is down.
  systemd.services.klangk = {
    description = "Klangk";
    after = [ "network.target" ];
    wantedBy = [ ];
    serviceConfig = {
      ExecStart = "${pkgs.devenv}/bin/devenv processes up";
      Environment = "DEVENV_TUI=false";
      User = "chrism";
      Group = "users";
      WorkingDirectory = "/home/chrism/klangk";
      Restart = "on-failure";
      RestartSec = 5;
    };
    path = [ "/run/wrappers" ];
  };
  
  # System maintenance (2026-08 cleanup follow-up): the journal had no
  # cap and grew to 4.1G over five months; pin it at 500M like the
  # manual vacuum. No GC was configured at all, which is how 70
  # system generations and a 32G store piled up — sweep weekly, dropping
  # generations and store paths older than 30 days.
  services.journald.settings.Journal.SystemMaxUse = "500M";

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };

  boot.kernel.sysctl."vm.overcommit_memory" = lib.mkForce "1"; # redis

}
