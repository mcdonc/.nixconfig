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
  # repoze.org DKIM signing private key (2048-bit RSA, selector "mail").
  # rspamd reads it straight out of /run/agenix -- see the dkim_signing
  # override below -- so the key is backed up in the repo and rotated via
  # agenix instead of living as unmanaged runtime state under /var/dkim.
  # The mailserver module's keygen ExecStartPre only fires when
  # /var/dkim/repoze.org.mail.key is absent, so it is a no-op now and the
  # stale /var/dkim key is simply unused. To rotate: mint a new pair,
  # re-encrypt this file, publish the matching mail._domainkey TXT at
  # Namecheap, rebuild, then restart rspamd.
  age.secrets."dkim-repoze-org-mail-key" = {
    file = ../secrets/dkim-repoze-org-mail-key.age;
    mode = "400";
    owner = "rspamd";
    group = "rspamd";
  };
  # inferguild.org DKIM signing private key (2048-bit RSA, selector
  # "mail"; minted 2027-01 alongside the zulip.inferguild.org
  # migration). Same wiring as the repoze.org key above: rspamd reads
  # it straight out of /run/agenix (dkim_signing override below), and
  # the public half lives in DNS as a mail._domainkey.inferguild.org
  # TXT at Namecheap. To rotate: mint a new pair, re-encrypt this
  # file, publish the matching TXT, rebuild, then restart rspamd.
  age.secrets."dkim-inferguild-org-mail-key" = {
    file = ../secrets/dkim-inferguild-org-mail-key.age;
    mode = "400";
    owner = "rspamd";
    group = "rspamd";
  };
  networking.hostId = "bd246190";
  networking.hostName = "arctor";
  system.stateVersion = "25.05";

  virtualisation.docker.enable = true;

  # The Zulip realm-admin API key the on-redeem hook (#573) reads from
  # /run/agenix. The hook runs as the guildhall service user, so the
  # secret is owned by it, mode 0400.
  age.secrets."zulip-guildhall-api-key" = {
    file = ../secrets/zulip-guildhall-api-key.age;
    owner = "guildhall";
    group = "guildhall";
    mode = "0400";
  };

  # inferguild guildhall: the OpenAI-compatible surface, ledger, and
  # release channel, root-mounted at hall.inferguild.org (moved off
  # the /guildhall/ path prefix of arctor.repoze.org on 2027-01; the
  # old prefix 301s to the new host with the prefix stripped). The
  # hall's own paths stay root-relative (/v1/*, /node, /link/*,
  # /beadle.sh, /release/*, /account*); linkBase is the bare host so
  # generated links (join approvals, the stamped installer) carry no
  # prefix.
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
    linkBase = "https://hall.inferguild.org";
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
    # The From domain is inferguild.org -- the guild's own domain, which
    # rspamd's DKIM signer covers (selector mail; see the dkim_signing
    # override above). The loopback relay (127.0.0.1:25) earns
    # LOCAL_OUTBOUND and signs the From, so a noreply@inferguild.org
    # address verifies and lands in the inbox. (Moved off
    # guildhall@repoze.org on 2027-01 with the domain cutover; the old
    # "repoze.org only" signing constraint no longer applies.)
    smtpFrom = "noreply@inferguild.org";

    # The doorbell (#121): queued blessings and member verdicts (#126)
    # mail the founder — the flags default empty ("mail off,
    # hand-delivery"), which is why the qwen4 proposal sat silent in
    # the queue on 2026-12-21. Postfix runs on this box, so the
    # default loopback relay (127.0.0.1:25) delivers.
    notifyEmail = "chrism@plope.com";
    notifyFrom = "noreply@inferguild.org";

    # The on-redeem hook (#573 / inferguild): every successful invite
    # redemption execs this command, which invites the new member to
    # Zulip. The hall runs it best-effort past the grant's commit; a
    # failure is logged and never fails the redeem. curl + jq come
    # from the closure; the Zulip API key is read from the agenix
    # secret declared above.
    onRedeemCmd =
      let
        zulipInvite = pkgs.writeShellApplication {
          name = "zulip-invite-on-redeem";
          runtimeInputs = [
            pkgs.curl
            pkgs.jq
          ];
          text = builtins.readFile ./arctor-zulip-invite-on-redeem.sh;
        };
      in
      "${zulipInvite}/bin/zulip-invite-on-redeem";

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
        # Zulip containers: their authenticated SMTP submissions do not
        # retry, so a greylist soft-reject would lose the mail (same
        # reasoning as the loopback entries above). The whole RFC1918
        # docker pool, because compose networks land on shifting
        # 172.17-172.31 subnets; the range is private, so only local
        # containers can present these sources.
        172.16.0.0/12
      ''}"
    ];
  '';

  # Point the repoze.org DKIM selector at the agenix-managed key above
  # rather than the /var/dkim/... file the mailserver module's keygen
  # would create. The module generates this same locals entry with a
  # /var/dkim path baked into the text; this override (same mechanism as
  # the greylist one above) repoints it at the agenix secret, mkForce'd
  # because the mailserver module defines this entry too. (The module's
  # keygen, which would otherwise re-mint the /var/dkim key, is disabled
  # right below.)
  services.rspamd.locals."dkim_signing.conf".text = lib.mkForce ''
    enabled = true;
    # Only sign explicitly configured domains
    try_fallback = false;
    # Allow for usernames w/o domain part
    allow_username_mismatch = true;
    # Don't normalize DKIM key selection for subdomains
    use_esld = false;

    domain {
      repoze.org {
        selectors [
          {
            path: "${config.age.secrets."dkim-repoze-org-mail-key".path}";
            selector: "mail";
          }
        ]
      }
      # inferguild.org: same selector/key pattern as repoze.org
      # (public half at mail._domainkey.inferguild.org, agenix secret
      # wired up above). Until the DNS TXT exists, outgoing inferguild
      # .org mail will carry signatures verifiers cannot validate, so
      # the domain only goes live in dkim signing once the record is
      # published -- see the mail domain cutover notes.
      inferguild.org {
        selectors [
          {
            path: "${config.age.secrets."dkim-inferguild-org-mail-key".path}";
            selector: "mail";
          }
        ]
      }
    }
  '';

  # Disable the mailserver module's DKIM keygen. It runs as rspamd's
  # ExecStartPre and re-mints /var/dkim/repoze.org.mail.{key,txt} whenever
  # they are absent. Now that the signing key is an agenix secret rspamd
  # reads straight out of /run/agenix (override above), the keygen is
  # obsolete: left in place it would just re-create an unused,
  # DNS-mismatched keypair under /var/dkim on every rspamd start. rspamd
  # has no other ExecStartPre, so clearing it is safe. (The stale
  # /var/dkim files get removed out-of-band.)
  systemd.services.rspamd.serviceConfig.ExecStartPre = lib.mkForce [ ];

  # repoze.org's DNS zone has been on Namecheap BasicDNS since 2026-12-31
  # (migrated off Gandi's nameservers; the domain itself has been
  # registered at Namecheap the whole time). Namecheap has no ACME-usable
  # DNS API and lego has no namecheap provider, so the old gandiv5 DNS-01
  # setup cannot answer challenges; all repoze.org certs use HTTP-01 (the
  # default; no acmeRoot = null, no dnsProvider), which works because this
  # host serves port 80 for the names it certifies. klangk.org was already
  # HTTP-01 and is unaffected.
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
      # guildhall moved to hall.inferguild.org (root-mounted; see the
      # vhost below). The old /guildhall prefix 301s there with the
      # prefix stripped, so old invite/signup links in mail keep
      # working -- the GET follows, and the page then stamps its form
      # actions onto the new host. API POSTs and the node websocket
      # do not follow the redirect; those clients repoint at the new
      # URL (the move is documented for members).
      locations."/guildhall" = {
        extraConfig = ''
          rewrite ^/guildhall(/.*)?$ https://hall.inferguild.org$1 permanent;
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

    # Zulip owns its hostname outright (no subpath support — see the
    # zulip block below); the stack's container nginx serves plain HTTP
    # on 80, published at 127.0.0.1:8901.
    #
    # 2026: migrated zulip.repoze.org -> zulip.inferguild.org
    # (SETTING_EXTERNAL_HOST in the zulip block below, plus the
    # django_site row in the Zulip database). The old name is kept as
    # a 301 redirect so bookmarks and links baked into old mail and
    # message history keep resolving; drop this vhost (and the zulip
    # A record in repoze.org's zone) once the old hostname goes quiet.
    virtualHosts."zulip.inferguild.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        proxyPass = "http://127.0.0.1:8901";
        proxyWebsockets = true;
        extraConfig = ''
          proxy_set_header Host $host;
          proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
          proxy_set_header X-Forwarded-Proto $scheme;
          proxy_set_header X-Real-IP $remote_addr;
          # (no proxy_http_version here: proxyWebsockets already emits
          # it, and duplicating it is an [emerg] config error)
          # Zulip's events API long-polls; buffering or a short read
          # timeout produces intermittent 502s (see the reverse-proxy
          # docs), and uploads need a raised body limit.
          proxy_buffering off;
          proxy_read_timeout 20m;
          client_max_body_size 100M;
        '';
      };
    };

    # guildhall: the OpenAI-compatible surface, ledger, and release
    # channel, root-mounted (linkBase is the bare host). Mirrors the
    # old /guildhall/ proxy on arctor.repoze.org: websockets for the
    # node socket, buffering off so streaming completions stream.
    virtualHosts."hall.inferguild.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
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

    virtualHosts."zulip.repoze.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        return = "301 https://zulip.inferguild.org$request_uri";
      };
    };

    # inferguild.org apex (and www, which the zone's wildcard A record
    # also lands here): the guild's web face is guildhall, root-
    # mounted at hall.inferguild.org (vhost above). Both 301 there,
    # path preserved, so links and API calls made against the bare
    # domain keep working. This is web-only: mail for the domain
    # (MX, SPF, DKIM) is served by the mailserver on 25/465/587/993
    # and is untouched by these vhosts.
    virtualHosts."inferguild.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        return = "301 https://hall.inferguild.org$request_uri";
      };
    };

    virtualHosts."www.inferguild.org" = {
      forceSSL = true;
      enableACME = true;
      locations."/" = {
        return = "301 https://hall.inferguild.org$request_uri";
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
      # inferguild.org added 2027-01: arctor now accepts mail for both
      # domains. The MX cutover (inferguild.org -> arctor) happens at
      # Namecheap only after this config is deployed and verified;
      # SPF/DKIM/DMARC TXT records for the domain should be published
      # alongside it.
      domains = [ "repoze.org" "inferguild.org" ];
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
        # chrism's inferguild.org identity: same password as
        # chrism@repoze.org (reuses the same bcrypt secret), catch-all
        # for the domain, forwarded to plope.com like the repoze.org
        # address (IMAP is off; chrism reads mail at plope.com).
        "chrism@inferguild.org" = {
          hashedPasswordFile = passfile;
          catchAll = [
            "inferguild.org" # receive all mails destined for inferguild.org
          ];
        };
        # SMTP AUTH account for the Zulip container (see the zulip
        # block below); mailbox unused, submission only.
        "zulip@repoze.org" = {
          hashedPasswordFile = config.age.secrets."zulip-email-password-bcrypt".path;
        };
      };

      forwards = {
        "chrism@repoze.org" = "chrism@plope.com";
        "chrism@inferguild.org" = "chrism@plope.com";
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
    # 2027-01 fix: these were both "permit_mynetworks, permit_sasl_authenticated,
    # reject". main.cf restrictions apply to every smtpd listener without a
    # per-service -o override -- including the port-25 inbound listener -- so
    # all external inbound mail was rejected (554 "Sender address rejected" on
    # RCPT, confirmed with a Gmail test to chrism@inferguild.org; repoze.org
    # inbound was equally broken). Submission (587/465) keeps its strict
    # SASL-only restrictions via submissionOptions above -- that is where the
    # any-domain-via-SASL behavior was actually wanted (06bdba1/37800fd).
    # Port 25 now: sanity-check sender/recipient domains via DNS, permit local
    # and virtual-domain delivery, and keep reject_unauth_destination as the
    # open-relay guard.
    smtpd_sender_restrictions = lib.mkForce "reject_unknown_sender_domain, permit";
    smtpd_recipient_restrictions = lib.mkForce "reject_unknown_recipient_domain, permit_mynetworks, reject_unauth_destination, permit";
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
  # `systemctl start soliplex`. The nginx /soliplex route was removed
  # 2026-12-31 (it only 502'd while the service was down); re-add it
  # if the service comes back.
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
  # `systemctl start klangk`. The nginx /klangk routes were removed
  # 2026-12-31 (they only 502'd while the service was down); re-add
  # them if the service comes back.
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
  
  # -----------------------------------------------------------------------
  # Zulip — official docker compose stack (ghcr.io/zulip/zulip-server).
  #
  # Zulip cannot be hosted under a URL prefix: zulip/zulip#11827 (open
  # since 2019, labeled "difficult", explicitly deprioritized) is the
  # tracking issue for example.com/zulip-style hosting, and the reverse
  # proxy docs only cover hostname vhosts. So it owns a subdomain, like
  # lock802.repoze.org does: zulip.repoze.org, which already resolves to
  # this box like every other repoze.org name. The host nginx fronts the
  # vhost with ACME HTTP-01; the stack's container nginx serves plain
  # HTTP on 80 (CERTIFICATES unset) published only on loopback.
  #
  # The compose files are rendered into /etc/zulip: compose.yaml is
  # verbatim from zulip/docker-zulip@main (fetched 2026-12-30, Zulip
  # 13.5-0), compose.override.yaml carries the deployment config.
  # Upgrading: re-fetch compose.yaml, bump the image tag, rebuild, then
  # on the box: cd /etc/zulip && docker-compose pull &&
  # docker-compose run --rm zulip app:init && systemctl restart zulip.
  #
  # First-time provisioning is manual (after this generation activates):
  #   cd /etc/zulip
  #   docker-compose run --rm zulip app:init
  #     # watch for "=== End Initial Configuration Phase ==="
  #   systemctl start zulip
  #   docker-compose exec -u zulip zulip \
  #     /home/zulip/deployments/current/manage.py generate_realm_creation_link
  # and open that link in a browser to create the organization.
  # Until then the zulip container crash-loops against the uninitialized
  # database; docker's restart policy keeps retrying, harmlessly.
  #
  # Memory: the stack idles around 1.5-2 GiB and this box has no swap,
  # so CONFIG_application_server__queue_workers_multiprocess is pinned
  # False below — otherwise the container sizes its queue mode against
  # the host's 3.8 GiB and picks the heavier multiprocess default.
  # -----------------------------------------------------------------------

  age.secrets."zulip-postgres-password" = {
    file = ../secrets/zulip-postgres-password.age;
    mode = "600";
  };
  age.secrets."zulip-memcached-password" = {
    file = ../secrets/zulip-memcached-password.age;
    # The memcached:alpine image runs its entrypoint as uid/gid
    # 11211 (memcache) and cats this file itself to build the SASL
    # pwdb; root:600 left the pwdb with an empty password and Zulip's
    # auth failed with bmemcached code 32. Group-readable by that gid.
    mode = "640";
    group = "11211";
  };
  age.secrets."zulip-rabbitmq-password" = {
    file = ../secrets/zulip-rabbitmq-password.age;
    mode = "600";
  };
  age.secrets."zulip-redis-password" = {
    file = ../secrets/zulip-redis-password.age;
    mode = "600";
  };
  age.secrets."zulip-secret-key" = {
    file = ../secrets/zulip-secret-key.age;
    mode = "600";
  };
  age.secrets."zulip-email-password" = {
    file = ../secrets/zulip-email-password.age;
    mode = "600";
  };
  age.secrets."zulip-email-password-bcrypt" = {
    file = ../secrets/zulip-email-password-bcrypt.age;
    mode = "600";
    owner = "postfix";
  };

  environment.etc."zulip/compose.yaml".text =
    # Verbatim upstream compose.yaml (zulip/docker-zulip@main, 2026-12-30).
    # Keep byte-identical for clean upgrade diffs; deployment-specific
    # config lives in compose.override.yaml below.
    # Source: https://raw.githubusercontent.com/zulip/docker-zulip/main/compose.yaml
    ''
---
services:
  database:
    image: "ghcr.io/zulip/zulip-postgresql:18"
    restart: unless-stopped
    secrets:
      - zulip__postgres_password
    environment:
      POSTGRES_DB: "zulip"
      POSTGRES_USER: "zulip"
      POSTGRES_PASSWORD_FILE: /run/secrets/zulip__postgres_password
    volumes:
      - "postgresql-18:/var/lib/postgresql:rw"
    attach: false
  memcached:
    image: "memcached:alpine"
    restart: unless-stopped
    command:
      - "sh"
      - "-euc"
      - |
        echo 'mech_list: plain' > "$$SASL_CONF_PATH"
        echo "zulip@$$HOSTNAME:$$(cat $$MEMCACHED_PASSWORD_FILE)" > "$$MEMCACHED_SASL_PWDB"
        echo "zulip@localhost:$$(cat $$MEMCACHED_PASSWORD_FILE)" >> "$$MEMCACHED_SASL_PWDB"
        exec memcached -S
    secrets:
      - zulip__memcached_password
    environment:
      SASL_CONF_PATH: "/home/memcache/memcached.conf"
      MEMCACHED_SASL_PWDB: "/home/memcache/memcached-sasl-db"
      MEMCACHED_PASSWORD_FILE: /run/secrets/zulip__memcached_password
    attach: false
  rabbitmq:
    image: "rabbitmq:4.2"
    restart: unless-stopped
    command:
      - "sh"
      - "-euc"
      - |
        export RABBITMQ_DEFAULT_PASS="$$(cat $$RABBITMQ_PASSWORD_FILE)"
        echo 'default_user = $$(RABBITMQ_DEFAULT_USER)' >> /etc/rabbitmq/rabbitmq.conf
        echo 'default_pass = $$(RABBITMQ_DEFAULT_PASS)' >> /etc/rabbitmq/rabbitmq.conf
        exec docker-entrypoint.sh rabbitmq-server
    secrets:
      - zulip__rabbitmq_password
    environment:
      RABBITMQ_DEFAULT_USER: "zulip"
      RABBITMQ_PASSWORD_FILE: /run/secrets/zulip__rabbitmq_password
    volumes:
      - "rabbitmq:/var/lib/rabbitmq:rw"
    attach: false
  redis:
    image: "redis:alpine"
    restart: unless-stopped
    command:
      - "sh"
      - "-euc"
      - '/usr/local/bin/docker-entrypoint.sh --requirepass "$$(cat $$REDIS_PASSWORD_FILE)"'
    secrets:
      - zulip__redis_password
    environment:
      REDIS_PASSWORD_FILE: /run/secrets/zulip__redis_password
    volumes:
      - "redis:/data:rw"
    attach: false
  zulip:
    image: "ghcr.io/zulip/zulip-server:13.5-0"
    restart: unless-stopped
    build:
      context: .
    ports:
      - name: smtp
        target: 25
        published: 25
        app_protocol: smtp
      - name: http
        target: 80
        published: 80
        app_protocol: http
      - name: https
        target: 443
        published: 443
        app_protocol: https
    secrets:
      - zulip__postgres_password
      - zulip__memcached_password
      - zulip__rabbitmq_password
      - zulip__redis_password
      - zulip__secret_key
      - zulip__email_password
    environment:
      # Default hostnames; configure your application in compose.override.yaml
      SETTING_REMOTE_POSTGRES_HOST: "database"
      SETTING_MEMCACHED_LOCATION: "memcached:11211"
      SETTING_RABBITMQ_HOST: "rabbitmq"
      SETTING_REDIS_HOST: "redis"
    volumes:
      - "zulip:/data:rw"
    ulimits:
      nofile:
        soft: 1000000
        hard: 1048576
    depends_on:
      - database
      - memcached
      - rabbitmq
      - redis
volumes:
  zulip:
  postgresql-18:
  rabbitmq:
  redis:
    '';

  environment.etc."zulip/compose.override.yaml".text =
    # Deployment-specific Zulip config, merged over compose.yaml by
    # docker compose. Secrets are agenix-rendered at /run/agenix/<name>;
    # the image writes every zulip__* secret into the container's
    # /etc/zulip/zulip-secrets.conf, and the dependency containers read
    # theirs via the *_FILE env vars in compose.yaml.
    ''
secrets:
  zulip__postgres_password:
    file: /run/agenix/zulip-postgres-password
  zulip__memcached_password:
    file: /run/agenix/zulip-memcached-password
  zulip__rabbitmq_password:
    file: /run/agenix/zulip-rabbitmq-password
  zulip__redis_password:
    file: /run/agenix/zulip-redis-password
  zulip__secret_key:
    file: /run/agenix/zulip-secret-key
  zulip__email_password:
    file: /run/agenix/zulip-email-password

services:
  zulip:
    # compose.yaml publishes 25/80/443, but this box's nginx owns
    # 80/443 and postfix owns 25. !override replaces the list (a plain
    # redeclaration would merge/append — verified via `docker compose
    # config` on this box) with a loopback publish for nginx to front.
    ports: !override
      - "127.0.0.1:8901:80"
    environment:
      # The hostname users type into browsers; Zulip must own it
      # outright (no subpath support — zulip/zulip#11827).
      # Migrated from zulip.repoze.org (2027-01). Nothing in the
      # database stores the realm URL — Zulip 13 derives it at runtime
      # from EXTERNAL_HOST + the realm subdomain, and
      # zerver_realmdomain is empty — so flipping this setting plus a
      # container recreate is the whole migration; the 301 vhost below
      # keeps old links working.
      SETTING_EXTERNAL_HOST: "zulip.inferguild.org"
      # Doubles as the From address for support/notification mail
      # (FromAddress.SUPPORT = ZULIP_ADMINISTRATOR). Moved to
      # inferguild.org 2027-01 alongside the noreply addresses; that
      # domain is DKIM-signed and chrism@inferguild.org is a real
      # (catch-all) mailbox on this box.
      SETTING_ZULIP_ADMINISTRATOR: "chrism@inferguild.org"
      # Host-originated traffic (nginx -> the loopback-published port)
      # arrives from the compose network's gateway — a project-scoped
      # bridge (zulip_default, 172.18.0.0/16 at the time of writing,
      # not the legacy docker0), and its subnet can shift as networks
      # come and go. TRUST_GATEWAY_IP tracks whatever the gateway
      # currently is instead of pinning an address; without it Zulip
      # serves its "Configuration error" page (the request IP does not
      # match LOADBALANCER_IPS and X-Forwarded-Proto gets overwritten).
      TRUST_GATEWAY_IP: "True"
      # Outgoing mail: SASL-authenticated submission through this box's
      # own postfix (the zulip@repoze.org account below). This must be
      # the hostname, not the docker0 gateway IP: postfix's STARTTLS
      # cert is a Let's Encrypt cert for arctor.repoze.org, and
      # Django/smtplib verifies the cert hostname against whatever we
      # connect to, so pinning 172.17.0.1 fails the handshake ("IP
      # address mismatch") and silently drops every message — which is
      # exactly what ate the first round of invitations. The container
      # resolves arctor.repoze.org to the droplet's public address and
      # reaches it there (verified: TLS + SASL AUTH + relay to an
      # external MX all pass). Submission is permitted by
      # permit_sasl_authenticated above; the greylist whitelist below
      # keeps rspamd from soft-rejecting the container subnet on first
      # contact (Django's SMTP does not retry, so a soft-reject would
      # lose the mail — same reasoning as the loopback entry).
      SETTING_EMAIL_HOST: "arctor.repoze.org"
      SETTING_EMAIL_PORT: "587"
      SETTING_EMAIL_USE_TLS: "True"
      SETTING_EMAIL_HOST_USER: "zulip@repoze.org"
      # Outgoing From addresses live on domains rspamd's DKIM signer
      # covers (see the dkim_signing override above: repoze.org and,
      # since 2027-01, inferguild.org), so a subdomain or unsigned
      # From would land in spam. The noreply defaults derive from
      # EXTERNAL_HOST and would land on zulip.inferguild.org's apex,
      # so pin them explicitly; inferguild.org is DKIM-signed, so
      # these verify (proton: dkim=pass on the 2027-01 cutover tests).
      SETTING_NOREPLY_EMAIL_ADDRESS: "noreply@inferguild.org"
      SETTING_TOKENIZED_NOREPLY_EMAIL_ADDRESS: "noreply-{token}@inferguild.org"
      # This box has no swap and the container sizes itself against the
      # host's memory: pin the lighter multithreaded queue mode instead
      # of the multiprocess default.
      CONFIG_application_server__queue_workers_multiprocess: "False"
    '';

  # Boot-time bring-up of the stack. The compose *plugin* only exists in
  # interactive user profiles, so the service gets the standalone v2
  # binary via path. Restart=on-failure re-runs the oneshot if e.g. the
  # first-boot image pull hits a flaky network.
  systemd.services.zulip = {
    description = "Zulip docker compose stack";
    after = [ "docker.service" "network-online.target" ];
    wants = [ "docker.service" "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    path = [ pkgs.docker-compose ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = "30s";
      WorkingDirectory = "/etc/zulip";
    };
    script = "docker-compose up -d";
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
