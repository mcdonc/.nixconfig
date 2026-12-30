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

## 3. Migration procedure (zero-downtime order)

1. **Pre-populate Namecheap first** — add every record above in Namecheap's DNS
   panel while NS still points at Gandi. The Namecheap zone sits dormant, so this
   is safe.
2. **Verify against Namecheap's NS before flipping** — query them directly even
   before the switch, e.g.
   `dig @dns1.registrar-servers.com arctor.repoze.org`
   (use whatever NS Namecheap shows you). Confirm records match.
3. **Flip the nameservers** — Namecheap domain panel → repoze.org → Domain →
   Nameservers → change from the Gandi ones to **Namecheap BasicDNS** (Namecheap
   shows the exact pair, typically `dns1.registrar-servers.com` /
   `dns2.registrar-servers.com`). Do not hand-enter NS/SOA records — Namecheap
   generates those for the zone it hosts.
4. **Wait for propagation** (minutes to a few hours). Until it fully flips, some
   resolvers still get the old Gandi zone, so `zulip.repoze.org` may keep hitting
   the old box until then. That is expected.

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