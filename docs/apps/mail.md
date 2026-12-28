# Mail

[Stalwart](https://stalw.art) is the mail server, [Bulwark](https://bulwarkmail.org)
the webmail. Both run in namespace `mail`, in their own Flux layer
`flux/55_mail`, so a failing configuration job does not hold up `apps`.
`lubla.nl` is the only mail domain so far; `luukblankenstijn.nl` stays at
Proton until it is moved.

| Host | What |
| --- | --- |
| `mail.luukblankenstijn.nl` | Bulwark through Traefik; SMTP 25, submission 587 (STARTTLS), submissions 465 and IMAPS 993 through the frp tunnel; MX target of `lubla.nl` |
| `jmap.luukblankenstijn.nl` | Stalwart's HTTP listener through Traefik: JMAP, OAuth discovery, `/account`. `/admin` and `/metrics` are refused at Traefik |

```mermaid
flowchart LR
  internet[Internet] -->|MX, 25/465/587/993| edge[edge frps]
  edge -->|PROXY v2| frpc[frpc pod]
  frpc --> stalwart[Stalwart]
  stalwart -->|587 STARTTLS, SMTP user| smtp2go[SMTP2GO mail-eu2]
  browser[Browser] --> traefik[Traefik]
  traefik --> bulwark[Bulwark]
  traefik --> stalwart
  stalwart --> postgres[(Postgres stalwart)]
  stalwart --> garage[(Garage bucket stalwart)]
```

## Delivery

- Inbound: `lubla.nl` MX points at `mail.luukblankenstijn.nl` (an A record on
  the edge, not the wildcard CNAME). frpc forwards 25, 465, 587 and 993 to the
  `stalwart` Service with PROXY protocol v2. Stalwart's mail listeners trust the
  PROXY header from `10.42.0.0/16`; only namespace `frpc` may reach those ports
  (NetworkPolicy `stalwart`), so no other pod can forge a client address.
- Outbound: route `smtp2go` relays every message for a non-local domain to
  `mail-eu2.smtp2go.com:587` with the SMTP user from OpenBao
  `secret/mail/stalwart`. TLS strategy `relay` requires STARTTLS and turns MTA-STS
  and DANE off; certificates are verified. Mail to a domain Stalwart hosts is
  delivered locally and never reaches the relay.
- `lubla.nl` has catch-all `me@lubla.nl`: every address of the domain lands in
  that mailbox. The target must be an existing account; a catch-all to a missing
  one makes Stalwart accept every message and bounce it afterwards through
  SMTP2GO.
- SMTP2GO is on the free plan: 1,000 messages a month, 200 a day. Bounces from
  remote servers go to SMTP2GO's return domain `em1336153.lubla.nl` and show up in
  its dashboard, not in Stalwart.
- Stalwart sends no reports to other domains: DMARC aggregate and failure, TLS,
  SPF and DKIM reports are off, so they don't use the SMTP2GO quota. Reports
  other servers send about `lubla.nl` still arrive at `dmarc@lubla.nl`.

## DNS

`terraform/10_edge`: `dns.tf` holds `mail.luukblankenstijn.nl`; `dns-lubla.tf`
holds the `lubla.nl` records, including the apex and wildcard for
[websites](../cluster/edge.md#the-edge-vps) (zone id `lubla_zone_id` in
`secrets/cloudflare.yaml`).

| Record | Value |
| --- | --- |
| apex MX | `10 mail.luukblankenstijn.nl` (imported; replaced the null MX `0 .`) |
| `em1336153` CNAME | `return.smtp2go.net` (SMTP2GO return path; SPF passes here) |
| `s1336153._domainkey` CNAME | `dkim.smtp2go.net` (SMTP2GO's DKIM, aligned with `lubla.nl`) |
| `link` CNAME | `track.smtp2go.net` (SMTP2GO tracking domain) |
| `v1-ed25519-20261211._domainkey`, `v1-rsa-20261211._domainkey` TXT | Stalwart's own DKIM keys |
| apex TXT | `v=spf1 include:spf.smtp2go.com -all` |
| `_dmarc` TXT | `p=none`, reports to `dmarc@lubla.nl` |

Stalwart generated its DKIM keys at first start (`dkimManagement: Automatic`)
and keeps them in Postgres. The TXT values were copied from the domain's zone
file (`stalwart-cli get domain <id> --fields dnsZoneFile`). Without a DNS
provider configured in Stalwart the keys are never rotated; a new data store
means new keys and new TXT records.

## Configuration

Stalwart keeps its settings in its data store. Only `config.json` (the Postgres
data store, password from the environment) is a file; everything else is the
plan `flux/55_mail/mail/plan.ndjson`, applied with
[`stalwart-cli apply`](https://stalw.art/docs/management/cli/apply) by Job
`stalwart-plan` (`apply.sh`). The plan uses `upsert`, `reconcile` and `update`
only, so it can be applied any number of times. Listeners are reconciled to
exactly the five in the plan; the Job restarts Stalwart after every apply,
because listener changes need a restart.

The plan holds no secrets. Credentials are `EnvironmentVariable` secrets that
Stalwart reads from Secret `stalwart` (ESO); the TLS key and certificate are
files from Secret `mail-tls` (cert-manager, `letsencrypt-dns`). The SMTP2GO user
name is substituted into the plan when the Job runs.

The plan ConfigMap comes from a `configMapGenerator`, so a change renames it and
changes the Job's pod template. The Job carries
`kustomize.toolkit.fluxcd.io/force: enabled`, so Flux recreates it and the plan
runs again. A change made in Stalwart's admin UI stays until the next apply
overwrites it.

### Bootstrap and the API key

On a fresh data store no administrator exists. The first run of the Job:

1. writes Secret `stalwart-recovery` with a random `STALWART_RECOVERY_ADMIN`,
   which the Deployment reads (`optional: true`), and restarts Stalwart;
2. applies the plan as the recovery administrator, which creates the internal
   account `provisioner@mail.luukblankenstijn.nl` with role Admin in domain
   `mail.luukblankenstijn.nl` (internal directory, no DKIM);
3. creates an API key for that account and stores it in Secret
   `stalwart-api-key`;
4. deletes `stalwart-recovery` and restarts Stalwart, so the recovery
   administrator is gone.

Every later run authenticates with the API key, which works for the management
API only, not for SMTP or IMAP. The provisioner has no password: with the OIDC
directory as the server default, Stalwart refuses password credentials on any
account. If bootstrap fails halfway, the Job deletes `stalwart-recovery` and
restarts Stalwart before it exits. To bootstrap again, delete Secret
`stalwart-api-key` and rerun the Job (`kubectl -n mail delete job
stalwart-plan`, then reconcile Kustomization `mail`).

## Logins

Accounts come from Authentik: OIDC directory `Authentik`, which is also the
server default (`Authentication.directoryId`), validates the access tokens
Authentik issues to client `bulwark` (`terraform/50_authentik-config/bulwark.tf`).
The account name is claim `mail_username` (the local part of the Authentik email
address, from scope mapping `Stalwart: mail`) plus domain `lubla.nl`. Stalwart
creates the account at its first sign-in, so sign in once before mail for it can
be delivered.

Stalwart rejects tokens without one of its scopes. Bulwark requests
`urn:ietf:params:oauth:scope:mail` and `urn:stalwart:oauth:scope:full`; `full`
is needed to manage app passwords. Access is bound to group `infra-admins`.

IMAP and SMTP clients cannot use the Authentik password. Create an app password
in Bulwark's account settings and configure the client by hand:

| Setting | Value |
| --- | --- |
| IMAP | `mail.luukblankenstijn.nl`, 993, SSL/TLS |
| SMTP | `mail.luukblankenstijn.nl`, 465 SSL/TLS or 587 STARTTLS |
| User | the full address, e.g. `me@lubla.nl` |
| Password | the app password |

AI agents reach the mailbox through the
[MCP gateway](../cluster/agents.md#mail-approvals), with a Stalwart API key of
`me@lubla.nl`.

## Bulwark

`ghcr.io/bulwarkmail/webmail`, one replica, Longhorn volume `bulwark` for synced
settings. The admin config is `bulwark-config.json`, mounted read-only with
`ADMIN_CONFIG_READONLY`; there is no admin password, so the admin console is off.
Users' browsers talk to `jmap.luukblankenstijn.nl` directly, which is why
Stalwart's HTTP listener is public and allows CORS. Stalwart reads the client
address from `X-Forwarded-For` (one hop, Traefik); its HTTP listener is reachable
only from Traefik, Bulwark, the plan Job and namespace `observability`.

## Storage

| What | Where |
| --- | --- |
| Data, settings, accounts | Postgres database `stalwart` (`terraform/40_databases`), TLS to `postgres.luukblankenstijn.nl` |
| Message and attachment blobs | Garage bucket `stalwart` (`terraform/50_garage`) |
| Bulwark settings | Longhorn volume `bulwark` |

Both Stalwart stores are covered by the existing [backups](../databases/backups.md).

## Monitoring

ServiceMonitor `stalwart` scrapes `/metrics/prometheus` with basic auth (user
`prometheus`, password `metrics_password` in `secret/mail/stalwart`). The
blackbox exporter probes SMTP with STARTTLS and IMAPS on
`mail.luukblankenstijn.nl` through the edge, and both HTTPS hosts. Alerts are in
group `mail` of `rules/apps.yaml`, see [Alerting](../observability/alerting.md).

Event counters are `stalwart_<event>_total`, for example
`stalwart_delivery_auth_failed_total` and `stalwart_queue_rescheduled_total`.
Stalwart 1.2 exports no queue-size gauge, so a growing queue shows as repeated
reschedules (`MailRelayDeferring`).

## Not done yet

- DNSBL lookups: the node resolves through 1.1.1.1 and 8.8.8.8, and Spamhaus
  refuses queries from public resolvers, so Stalwart's DNSBL checks return
  nothing. A recursive resolver for Stalwart would fix that.
- The move of `luukblankenstijn.nl`: add the domain with a catch-all to the
  same account. Whether the account's primary address can change to
  `@luukblankenstijn.nl` is not tested.
