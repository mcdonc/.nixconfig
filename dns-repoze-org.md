# repoze.org DNS records — Gandi → Namecheap migration reference

Generated 2026-12-30 by querying the live Gandi-hosted zone from keithmoon.

**Registrar:** NameCheap, Inc. (the domain is registered here — this is where the
nameserver flip happens).
**Current DNS host:** Gandi (`ns-71-a.gandi.net`, `ns-47-b.gandi.net`,
`ns-239-c.gandi.net`; SOA `ns1.gandi.net`).

> **Authoritative source:** this list was discovered via DNS queries (apex, mail
> records, and every subdomain referenced by arctor's certificates/config). It is
> complete as far as DNS can show, but **cross-check it against the Gandi panel's
> zone export** before flipping — Gandi can display/download every record,
> including any for subdomains nobody references or record types DNS probing
> might miss.

There are no AAAA, SRV, or CNAME records in the zone.

## 1. Apex + email records (critical)

| Type | Host | Value | Priority |
|------|------|-------|----------|
| A | `@` | `104.131.17.217` | — |
| MX | `@` | `arctor.repoze.org` | `10` |
| TXT (SPF) | `@` | `v=spf1 a:arctor.repoze.org -all` | — |
| TXT (DKIM) | `mail._domainkey` | `v=DKIM1; k=rsa; s=email; p=MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQCdXqcpojYkxYuou0F8TMKtTyPRtiu7n80OYT/Rzx7J9dmBBeea7/puQ8yUXZMMxCzQvuahZYNDuxzhty+i3SGRw6XDbrmv4tJxYH7g1QcMNBsCM8asyOAdvPJlR8VhpZBg4cbpQoQv+UFMOI+0Zjh+U1/RtyoofEQSiPrlgrSqjwIDAQAB` | — |
| TXT (DMARC) | `_dmarc` | `v=DMARC1; p=none` | — |

## 2. Subdomains (all A records)

| Host | Current value | Notes |
|------|---------------|-------|
| `arctor` | `104.131.17.217` | arctor itself |
| `jupyterhub` | `104.131.17.217` | arctor |
| `lock802` | `104.131.17.217` | arctor |
| `lock802ws` | `104.131.17.217` | arctor |
| `pydio-token-service` | `159.203.118.214` | different DO droplet |
| `rag` | `159.203.118.214` | different DO droplet |
| `arctor-root` | `192.241.181.224` | old/Apache box |
| `bouncer-arctor` | `192.241.181.224` | old/Apache box |
| `klangk` | `192.241.181.224` | old/Apache box |
| `lock802ws-arctor` | `192.241.181.224` | old/Apache box |
| `ragclient` | `192.241.181.224` | old/Apache box |
| `zulip` | `192.241.181.224` → **`104.131.17.217`** | the intended change; point at arctor |

The `192.241.181.224` entries all point at an old Ubuntu/Apache box. Replicate them
as-is for a faithful migration, or repoint/clean them up if those services are dead
(only `zulip` strictly needs to change for the Zulip deployment).

## 3. Migration procedure (corrected — there is a short downtime window)

custom dns is


ns-239-c.gandi.net
ns-47-b.gandi.net
ns-71-a.gandi.net

**Namecheap will not let you pre-populate records while the domain's nameservers
point at Gandi.** The "Advanced DNS" tab / "Host Records" section only appears
once the domain uses Namecheap's own nameservers (BasicDNS / PremiumDNS / FreeDNS);
with third-party nameservers it is hidden (Namecheap KB 9434 and KB 319). So the
order is the reverse of what you might expect — **switch nameservers first, then
add records** — and there is an unavoidable short window where the domain may not
resolve for resolvers that have already picked up the new nameservers.

1. **(Recommended, a day ahead) Lower the TTL on the Gandi records** to ~300s so
   caches clear quickly once you switch.
2. **Switch nameservers to Namecheap BasicDNS** — Namecheap → Domain List →
   **Manage** (repoze.org) → **Nameservers** section → choose **Namecheap
   BasicDNS** (`dns1.registrar-servers.com` / `dns2.registrar-servers.com`) →
   save (the checkmark). The Advanced DNS tab appears once this is set. Do not
   hand-enter NS/SOA records — Namecheap generates those for the zone it hosts.
3. **Immediately add every record** from the tables above in Advanced DNS → Host
   Records (keep this file open to paste from). Do it in one sitting — the
   downtime window is however long this step takes. Namecheap's BasicDNS zone is
   empty (at most a default/parking record) until you add them, so resolvers that
   have switched to Namecheap's NS get no answer for your domain until you do.
4. **Do not delete the Gandi zone yet** — it stays as the fallback for resolvers
   still querying it during propagation.
5. **Verify** by querying Namecheap's NS directly:
   `dig @dns1.registrar-servers.com arctor.repoze.org` (and spot-check the mail
   records: MX, the SPF/DKIM/DMARC TXTs).
6. **Wait for full propagation** — nameserver changes can take up to 24–48h to be
   global (Namecheap's own estimate), though most resolve much sooner; new records
   normally take ~30 min to take effect on the NS that serve them.

**Mitigation:** do the switch + record entry during a low-traffic window with this
inventory open so step 3 is fast.

**If you only need `zulip.repoze.org` working:** skip the migration for now and
just change the single `zulip` A record at **Gandi** to `104.131.17.217`. That
takes effect within the record's TTL and needs no nameserver change — Zulip will
work while the Namecheap move happens separately at your leisure.

## 4. Warnings

- **Email records must be exact.** A typo in MX/SPF/DKIM/DMARC breaks mail for the
  whole domain. Double-check those five against the Gandi export.
- **The DKIM key is 1024-bit** (`MIGfMA0G…` is a 1024-bit RSA key). Gmail and Yahoo
  have required **2048-bit** DKIM since Feb 2024, so mail from `@repoze.org` to
  Gmail is very likely failing DKIM now, independent of this migration. Follow-up:
  regenerate a 2048-bit key in nixos-mailserver on arctor and update both the
  private key and this DNS record (a coordinated key swap — separate from the DNS
  move).

## Post-migration

Once the NS flip has propagated, re-trigger the Let's Encrypt fetch for
`zulip.repoze.org` on arctor (replacing the self-signed fallback cert that was
issued because the old DNS pointed Let's Encrypt at the wrong box), reload nginx,
and verify `https://zulip.repoze.org` end-to-end.
