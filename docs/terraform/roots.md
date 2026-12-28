# OpenTofu roots

Every directory under `terraform/` is one OpenTofu root. The two-digit prefix is
the apply order on a fresh setup; equal prefixes are independent of each other.

## State

All roots use the same backend shape (`backend.tf`):

- S3 backend, bucket `luuk` on Hetzner Object Storage
  (`https://fsn1.your-objectstorage.com`, region `fsn1`), path-style,
  `use_lockfile = true` for locking;
- state and plan encryption enforced, `aes_gcm` with a PBKDF2 key derived from
  `var.state_passphrase`.

The root `.envrc` exports `TF_VAR_state_passphrase` from `secrets/tofu.yaml` and
`AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` from `secrets/s3.yaml`. Each root's
`.envrc` runs `source_up` and adds only its own secrets.

Each root has its own state key, and no root reads another's state. Values one
root produces for another travel through OpenBao (for example the Authentik
client for NetBird) or the cluster (for example the provisioner passwords).

`50_pki` has two sensitive outputs, read with
`tofu -chdir=terraform/50_pki output -json <name>`: `host_approles` (AppRole
`role_id`/`secret_id` per host) and `phone_certificates` (certificate, key and
CA chain per phone). See [Observability](../observability/index.md#device-ca).

## Roots

| Root | State key | Manages | `.envrc` adds |
| --- | --- | --- | --- |
| `10_edge` | `edge/terraform.tfstate` | Hetzner server `edge` and its firewall (ports from `nix/hosts/edge/ports.json`); Cloudflare records `hertzner.luukblankenstijn.nl`, `*.luukblankenstijn.nl` and `mail.luukblankenstijn.nl`, and for `lubla.nl` the apex, the wildcard and the [mail records](../apps/mail.md#dns) | `TF_VAR_hcloud_token`, `TF_VAR_cloudflare_api_token`, `TF_VAR_cloudflare_zone_id`, `TF_VAR_lubla_zone_id` |
| `20_cluster-bootstrap` | `cluster-bootstrap/terraform.tfstate` | namespace `sealed-secrets` and the pinned sealing key `sealing-key-pinned`; flux-operator and the FluxInstance, read from `flux/clusters/home/flux-system` | `TF_VAR_sealed_secrets_key` |
| `30_flux` | - | no configuration; step 30 is Flux reconciling `flux/` | - |
| `40_openbao-config` | `openbao-config/terraform.tfstate` | mount `secret`: generated secrets and values copied from sops; their policies and `secret-<namespace>` roles; mount `transit` | `TF_VAR_bao_jwt`, `TF_VAR_app_secrets`, `TF_VAR_frp_token`, `TF_VAR_netbird_secrets`, `TF_VAR_ntfy_heartbeat_token`, `TF_VAR_pi_tunnel_secret_key` |
| `40_s3-buckets` | `s3-buckets/terraform.tfstate` | buckets `luuk-postgres`, `luuk-mariadb`, `luuk-loki`, `luuk-mimir`; mount `s3` with their credentials, policies and `s3-<namespace>` roles | `TF_VAR_bao_jwt`, `TF_VAR_s3_access_key_id`, `TF_VAR_s3_secret_access_key` |
| `40_databases` | `databases/terraform.tfstate` | Postgres and MariaDB roles/users, databases and grants; mounts `postgres` and `mariadb` with credentials, policies and roles | `TF_VAR_bao_jwt` |
| `50_authentik-config` | `authentik-config/terraform.tfstate` | Authentik OAuth2 providers and applications `netbird`, `grafana`, `pingvin-share`, `bulwark` (scope mappings `Stalwart: mail`, `Stalwart: full`) and `mcp` (public client for the [MCP gateway](../cluster/agents.md)), each bound to group `infra-admins`, and the scope mapping `Pingvin Share: email, verified`; mount `authentik`; policies `authentik-observability-grafana`, `authentik-pingvin-share-pingvin-share` and roles `authentik-observability`, `authentik-pingvin-share` | `TF_VAR_bao_jwt` |
| `50_grafana-config` | `grafana-config/terraform.tfstate` | Grafana service account `mcp` (Editor) and its token for the [MCP gateway](../cluster/agents.md); `secret/agents/grafana` with policy `grafana-agents-grafana` and role `grafana-agents` | `TF_VAR_bao_jwt` |
| `50_stalwart-config` | `stalwart-config/terraform.tfstate` | the Stalwart API key of `me@lubla.nl` for the [MCP gateway](../cluster/agents.md), created over JMAP and revoked on destroy; `secret/agents/stalwart` with policy `stalwart-agents-stalwart` and role `stalwart-agents` | `TF_VAR_bao_jwt` |
| `50_garage` | `garage/terraform.tfstate` | the [Garage](../cluster/garage.md) layout of node `garage-0`, buckets and keys `niks3` and `stalwart` with their grants; mount `garage` with the key, policy `garage-niks3-niks3` and role `garage-niks3` | `TF_VAR_bao_jwt`; needs `kubectl -n garage port-forward svc/garage-admin 3903` |
| `50_niks3-signing` | `niks3-signing/terraform.tfstate` | transit key `niks3`, policies `niks3-signer` and `niks3-token-issuer`, token role and Kubernetes auth role `niks3-signer`; writes `flux/50_apps/niks3/signing/public-key` and `signature-name` | `TF_VAR_bao_jwt` |
| `50_pki` | `pki/terraform.tfstate` | PKI mounts `pki-devices` (root CA), `pki-hosts` and `pki-phone-<name>` (intermediates), per-host PKI roles, auth mount `approle` with roles `device-<host>`, the phone certificates; `secret/observability/device-ca` with policy `pki-traefik-device-ca` and role `pki-traefik`; `secret/home-assistant/device-hosts-ca` with policy `pki-home-assistant-device-hosts-ca` and role `pki-home-assistant` | `TF_VAR_bao_jwt` |
| `60_netbird-config` | `netbird-config/terraform.tfstate` | NetBird account settings, groups, policies, DNS zone, Authentik connector, users, setup key `servers-bootstrap` | `TF_VAR_bao_jwt`, `TF_VAR_netbird_token` |

`TF_VAR_bao_jwt` comes from `bao_jwt_export`, see
[OpenBao](../cluster/openbao.md#logging-in).

## What each root needs to reach

| Root | Needs |
| --- | --- |
| `10_edge` | Hetzner Cloud and Cloudflare APIs |
| `20_cluster-bootstrap` | the [LAN kubeconfig](../cluster/access.md#the-lan-kubeconfig) |
| `40_openbao-config`, `40_s3-buckets` | OpenBao at `https://openbao.luukblankenstijn.nl`, cluster access through the default kubectl context for the login token |
| `40_databases` | OpenBao; the LAN kubeconfig, to read `postgres/postgres-app` and `mariadb/mariadb-provisioner`; `192.168.1.78:5432` and `:3306` |
| `50_pki` | OpenBao, cluster access through the default kubectl context for the login token |
| `50_authentik-config` | OpenBao; Authentik at `https://auth.luukblankenstijn.nl` with the API token from `authentik/authentik-auth` key `AUTHENTIK_BOOTSTRAP_TOKEN`, read through the LAN kubeconfig |
| `50_grafana-config` | OpenBao; Grafana at `https://grafana.luukblankenstijn.nl` with basic auth as the chart's admin user, from Secret `observability/grafana` keys `admin-user` and `admin-password`, read through the LAN kubeconfig |
| `50_stalwart-config` | OpenBao; Stalwart at `https://jmap.luukblankenstijn.nl` with the provisioner's API key from Secret `mail/stalwart-api-key`, read through the LAN kubeconfig |
| `60_netbird-config` | OpenBao (`authentik/netbird/netbird`); NetBird at `https://netbird.luukblankenstijn.nl` |

`AUTHENTIK_BOOTSTRAP_TOKEN` is generated by `40_openbao-config`. Authentik only
reads that variable on its first start, so the same value is also created as an
API token in Authentik with `ak shell`.

## Applying

```sh
mint-kubeconfig          # the LAN token lives 24 hours
cd terraform/<root>      # direnv loads the root's .envrc
tofu init
tofu plan
tofu apply
```

Applies run from the operator machine on the home LAN; CI never applies.

## Order on a fresh setup

1. `10_edge`, then deploy the edge host (see [Edge](../cluster/edge.md#deploying-the-host)).
2. `20_cluster-bootstrap` against the new node. Flux then reconciles the
   [layers](../cluster/layers.md).
3. `40_openbao-config` and `40_s3-buckets` once OpenBao answers. `services` stays
   unready until they have written the frpc token and the bucket credentials.
4. `40_databases` once Postgres and MariaDB run.
5. `50_authentik-config` once Authentik runs and its API token exists, and
   `50_pki` (it writes into the `secret` mount of `40_openbao-config`).
6. `50_stalwart-config` once Stalwart runs and `me@lubla.nl` has signed in to
   Bulwark. `agents` stays unready until it has run.
7. `60_netbird-config` once NetBird runs. `users.tf` applies after the user's
   first Authentik login.

`40_openbao-config` reads `api_token` and `proxy_token` from
`secrets/netbird.yaml`. Both are minted by a running NetBird (`/api/setup` for
the owner's token, `netbird-server admin token create` for the proxy token),
while NetBird itself needs `secret/netbird/server` from that root. After the
tokens are added to `secrets/netbird.yaml`, re-apply `40_openbao-config`.
