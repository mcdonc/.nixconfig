let

  chrism = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOLXUsGqUIEMfcXoIiiItmGNqOucJjx5D6ZEE3KgLKYV ednesia";
  tseaver = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQC9wBXRN8LimFia9KNhTEypd7q9GzHTYeC301e6y+QEoeNzf9//JuL23vUMUbSAPWW3aLfTQd29FFq1l3aEGNSpKkx1VKqRHWqHBC7HV0auU3RKy+bjKbCdhcIIiz7Exaa4MVyDWTCdSd+tHDpERKt7flhe2KZ8nb1JFBm8mjxtz/yO6RZmEXYCuUwRO1NlfS2mNzXDoY8crUxIUFuhUu5UHe2p3tGV7EGcqVVWGNvlpNk5qk+uUvmxs73xcYChfL7y/EwTp0FFuTRZpuxPv7fKR5ofjzannbnvl1Sz2db2ep6VH++6L7iu/Ehjwsl3rO9Or18N7XQYw9NOAxe/AvdhcFWMspI/rGvOi+Pq9Bq+2Gs4RoBCcFfVGqxFayvUWFioTD86jHeDXDXbAi4NKgtX3IeY+yBsvUyAg/8YRgEMkoMwMUWPP0lpMC04M4NpJ7uOEzFhl+kp42cpGl68TN1s177odhc9fNG9w25f4lgu234FsJNAX1Y/9QAijQkpfac=";
  alan = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINOvQSBJUaI8r2koqX1RJAq2+z/3ia2C5b+6q3iTMS9n";
  users = [
    chrism
    tseaver
    alan
  ];

  lock802 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOFnEHDKsVdV89438jO9rP3j5aPZORwF3olq1cvqcSQa";
  thinknix52 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN8LfTzCOm6hUxuAFtNryGNsyPaGJFc8ELo5zUvI2SbU";
  thinknix50 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFPTy0vRtyQq5wSllW/41cqGP0BvbJpnLnGfZHlhRY5G";

  keithmoon = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAKM2Y/WyecPzlYwodof33IhLgazClRN+T1SHoaNM9Yv";
  # klangk-ci age identity strings
  klangk-ci = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHDdW6BYCnD10pxKJzhCBkWMvPeF/Si2eZ/Sq2fe0L4G";
  # Bootstrap age identity baked into the VM closure (secrets/klangk-ci-bootstrap.age.key):
  # agenix activation on a fresh boot needs a readable identity BEFORE /etc is
  # populated (agenixNewGeneration runs before the etc snippet), so the
  # ssh-host-key path cannot serve as first-boot identity.
  klangk-ci-bootstrap = "age1hqdyjvn0reanyf5nvacwp0nhp7ytfymfqch8ssaahz9pc5hmn4wsj7kfdl";
  arctor = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB0HfCNzDF+l0pM/u5D3aLGXu2ICxcJ/85rHElIHrI3v";
  enfold = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKHgIJDWfZbCNOS5F7f7xp7QhN8v7deNfY5QZRkQsAkO";
  systems = [
    lock802
    keithmoon
    thinknix52
    thinknix50
    arctor
    enfold
  ];

in

{
  "pjsua.conf.age".publicKeys = [
    chrism
    lock802
  ];
  "pjsip.conf.age".publicKeys = [
    chrism
    lock802
  ];
  "wssecret.age".publicKeys = [
    chrism
    lock802
    arctor
  ];
  "passwords.age".publicKeys = [
    chrism
    lock802
    arctor
  ];
  "doors.age".publicKeys = [
    chrism
    lock802
    arctor
  ];
  "wifi.age".publicKeys = [
    chrism
    lock802
  ];
  "chris-mail-password-bcrypt.age".publicKeys = [
    chrism
    arctor
  ];
  # repoze.org DKIM signing private key. rspamd reads it directly from
  # /run/agenix (see the dkim_signing override in hosts/arctor.nix).
  # Encrypted to chrism + arctor, matching the other arctor mail secrets.
  "dkim-repoze-org-mail-key.age".publicKeys = [
    chrism
    arctor
  ];
  # inferguild.org DKIM signing private key (2048-bit RSA, selector
  # "mail", minted 2027-01 alongside the zulip.repoze.org ->
  # zulip.inferguild.org migration). Same wiring as the repoze.org key:
  # rspamd's dkim_signing.conf points at /run/agenix directly; the
  # public half goes in DNS as mail._domainkey.inferguild.org TXT.
  # Encrypted to chrism + arctor, matching the other arctor mail secrets.
  "dkim-inferguild-org-mail-key.age".publicKeys = [
    chrism
    arctor
  ];
  "chris-mail-password.age".publicKeys = [
    keithmoon
    chrism
  ];
  # Zulip docker stack (arctor): service passwords, Zulip's secret_key,
  # and the SMTP AUTH pair for the zulip@repoze.org mail account (the
  # plaintext feeds the zulip container; the bcrypt hash feeds
  # mailserver.accounts' hashedPasswordFile).
  "zulip-postgres-password.age".publicKeys = [
    chrism
    arctor
  ];
  "zulip-memcached-password.age".publicKeys = [
    chrism
    arctor
  ];
  "zulip-rabbitmq-password.age".publicKeys = [
    chrism
    arctor
  ];
  "zulip-redis-password.age".publicKeys = [
    chrism
    arctor
  ];
  "zulip-secret-key.age".publicKeys = [
    chrism
    arctor
  ];
  "zulip-email-password.age".publicKeys = [
    chrism
    arctor
  ];
  "zulip-email-password-bcrypt.age".publicKeys = [
    chrism
    arctor
  ];
  "chris-mail-sasl.age".publicKeys = [
    chrism
    keithmoon
    arctor
    lock802
    thinknix50
    thinknix52
  ];
  "enfold-gemini-key.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-pat.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-pydio-service-token.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-view-user-password.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-openai-api-key.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-openrouter-api-key.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-pydio-realm-pem.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-droplet-passwords.age".publicKeys = [
    chrism
    alan
    tseaver
  ];
  "enfold-slack-notify-url.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
  ];
  "enfold-cachix-authtoken.age".publicKeys = [
    chrism
    alan
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
    lock802
  ];
  "mcdonc-cachix-authtoken.age".publicKeys = [
    chrism
    tseaver
    keithmoon
    arctor
    enfold
    thinknix52
    thinknix50
    lock802
  ];
  "mcdonc-unhappy-cachix-authtoken.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
  ];
  "infershare-cachix-authtoken.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
  ];
  "enfold-ngpt.age".publicKeys = [
    chrism
    tseaver
    enfold
  ];
  "enfold-oai.age".publicKeys = [
    chrism
    tseaver
    enfold
  ];
  "gandi-api.age".publicKeys = [
    chrism
    tseaver
    arctor
    enfold
    keithmoon
    thinknix52
    thinknix50
  ];
  "enfold-alan-pat.age".publicKeys = [
    chrism
    alan
    enfold
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "mcdonc-logfire-api-key.age".publicKeys = [
    chrism
    enfold
  ];
  "enfold-logfire-api-key.age".publicKeys = [
    chrism
    enfold
    tseaver
    alan
  ];
  "enfold-asksage-api-key.age".publicKeys = [
    chrism
    enfold
    tseaver
    alan
  ];
  "mcdonc-ubuntu-pro-attach.age".publicKeys = [
    chrism
    enfold
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "mcdonc-aws-secret-access-key.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "mcdonc-aws-access-key-id.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "netgear-cm1200-authorization.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "gh-cachix-authtoken.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "zai-authtoken.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "zai-authtoken-chrism2.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "zai-authtoken-chrism3.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "zai-authtoken-alan.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "kimi-authtoken-alan.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    thinknix50
    lock802
    arctor
  ];
  "pocket-id-encryption-key.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
  ];
  "pocket-id-static-api-key.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
  ];
  "github-runner-klangk.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
    klangk-ci
    klangk-ci-bootstrap
  ];
  "github-runner-msks.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
  ];
  "guild-engine-pem.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
  ];
  # The VM's fixed ssh host key (see klangk-ci-host-key.README). Encrypted
  # so it can be deployed into the VM without a plaintext copy in the repo.
  "klangk-ci-host-key.age".publicKeys = [
    chrism
  ];
  "msks-apt-signing-key.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
  ];
  "c7n-databricks-token.age".publicKeys = [
    chrism
    keithmoon
    thinknix52
  ];
  "chrism-guildhall-token.age".publicKeys = [
    chrism
    keithmoon
    arctor
  ];
  "chrism-inferguild-api-key.age".publicKeys = [
    chrism
    keithmoon
    arctor
  ];
  "inferguild-github-key.age".publicKeys = [
    chrism
    keithmoon
    arctor
  ];
  # Zulip realm-admin API key for the guildhall --on-redeem-cmd hook
  # (inferguild #573): hosts/arctor-zulip-invite-on-redeem.sh reads it
  # from /run/agenix and invites each newly-redeemed member to Zulip.
  # The key's account (chrism@plope.com, the realm owner) is what sends
  # the invites. Encrypted to chrism + arctor, matching the other
  # arctor service secrets; keithmoon has no use for it.
  "zulip-guildhall-api-key.age".publicKeys = [
    chrism
    arctor
  ];
}
