# Home infrastructure

One repository for the home k3s cluster (`home-server`, a single node on the
home LAN at `192.168.1.78`), the public edge VPS, the NixOS hosts they run on,
and the OpenTofu roots that configure what runs on them.

| Directory | Contents |
| --- | --- |
| `flux/` | Everything the cluster runs, reconciled by Flux in numbered layers. See [Flux layers](cluster/layers.md). |
| `terraform/` | OpenTofu roots. The two-digit prefix is the apply order on a fresh setup; equal prefixes are independent. See [Roots](terraform/roots.md). |
| `nix/` | The NixOS hosts `edge`, `home-server` and `home-gateway` (`nix/hosts/`), the dev shell, `mint-kubeconfig` and the docs build. See [NixOS hosts](hosts.md). |
| `secrets/` | sops-encrypted bootstrap material needed before OpenBao exists. See [Secrets](cluster/secrets.md). |

## What runs where

| Piece | Page |
| --- | --- |
| Operating systems of the edge, the k3s node and Home Assistant | [NixOS hosts](hosts.md) |
| Internet → edge VPS → frp tunnel → Traefik | [Edge and public ingress](cluster/edge.md) |
| `kubectl`, Helm and OpenTofu against the cluster | [Cluster access](cluster/access.md) |
| Secret storage and delivery into namespaces | [OpenBao](cluster/openbao.md), [Secrets](cluster/secrets.md) |
| Mesh VPN, login, Kubernetes API over the mesh | [NetBird](cluster/netbird.md) |
| Services published through NetBird | [NetBird reverse proxy](cluster/reverse-proxy.md) |
| AI agent access to Home Assistant, Grafana, Flux, Kubernetes and mail | [MCP gateway](cluster/agents.md) |
| The 3D printer's Wi-Fi on home-gateway, Home Assistant and slicer access | [3D printer](apps/printer.md) |
| Exposing services on devices outside the cluster through tunnelrs | [tunnelrs](apps/tunnelrs.md) |
| Shared database servers | [Postgres](databases/postgres.md), [MariaDB](databases/mariadb.md) |
| What is backed up, where, and how to restore | [Backups](databases/backups.md) |
| Metrics, logs, Grafana, device ingest over mTLS | [Observability](observability/index.md) |
| Alerts to the phone through ntfy | [Alerting](observability/alerting.md) |

## Applications

Everything in `flux/50_apps`. Hostnames are under `luukblankenstijn.nl`.

| App | Host | State |
| --- | --- | --- |
| Authentik | `auth` | Postgres `authentik` |
| CI runners | no ingress; GitHub Actions `runs-on: home`. See [CI runners](apps/ci.md) | Longhorn volume `nix-store` |
| Grafana | `grafana`; device ingest on `logs` and `metrics`, mTLS only | Postgres `grafana`; Loki and Mimir in buckets `luuk-loki`, `luuk-mimir` |
| Grimmory | `grimmory` | MariaDB `grimmory`, Longhorn volumes `data`, `books` |
| Home Assistant | `home-assistant`, mTLS only; zigbee2mqtt frontend on `zigbee2mqtt`, mTLS only; MQTT on `mqtt`, client certificate. See [Home Assistant](apps/home-assistant.md) | Longhorn volumes `config`, `mosquitto` |
| Longhorn UI | `longhorn`, behind Authentik forward auth | - |
| Mail (Stalwart, Bulwark) | `mail` (webmail), `jmap`; SMTP/IMAP on `mail` through the edge; layer `flux/55_mail`. See [Mail](apps/mail.md) | Postgres `stalwart`, Garage bucket `stalwart`, Longhorn volume `bulwark` |
| Matrix | `matrix`, `account` (login); `/.well-known/matrix` on the apex. See [Matrix](apps/matrix.md) | Postgres `synapse`, `mas`, `bridge_whatsapp`, `bridge_signal`, Longhorn volume `media` |
| Minecraft | Scaled to 0 replicas (`replicaCount` in the HelmRelease); Traefik entrypoints `minecraft` (25565/tcp) and `voicechat-udp` (24454/udp) stay on the node | Longhorn volume, kept |
| memo | `memo` (mTLS only), `disco`; raw TCP `sync:22000`, `st-relay:22067`. See [memo](apps/memo.md) | Longhorn volumes `registry`, `discovery`, `syncthing` |
| ntfy | `ntfy`, mTLS only | Longhorn volume `data` (SQLite) |
| NetBird | `netbird` | Postgres `netbird`, `netbird_events`, `netbird_idp`, Longhorn volume `netbird-data` |
| niks3 (Nix binary cache) | `cache`, public read. See [niks3](apps/niks3.md) | Postgres `niks3`, Garage bucket `niks3` |
| Ollama | no ingress; NetBird sidecar only | Longhorn volume for models |
| Pingvin Share | `share`, Authentik OIDC. See [Pingvin Share](apps/pingvin-share.md) | Longhorn volume `data` (SQLite and files) |
| Shelfmark | `shelfmark`, behind Authentik forward auth | Longhorn volumes `books`, `config`, `downloads` |
| Traefik dashboard | `traefik`, behind Authentik forward auth | - |
| Vaultwarden | `vaultwarden` | Postgres `vaultwarden`, volume `data` |

Forward auth is the Traefik Middleware `authentik/proxy-auth`. The proxy
providers, their applications and access bindings, and the embedded outpost are
OpenTofu in `terraform/50_authentik-config/forward-auth.tf`; a new forward-auth
app is one entry in `local.forward_auth_apps`. Every app is bound to group
`infra-admins`; `public = true` also binds group `public`, whose members are
managed in the Authentik UI. Shelfmark is additionally open to group
`Booklore`. The IngressRoute `authentik/auth-redirect` sends
`/outpost.goauthentik.io/` on every subdomain of `luukblankenstijn.nl` and
`lubla.nl` to Authentik.

The Minecraft chart puts its version in the `chart` and
`app.kubernetes.io/version` labels of the StatefulSet's `volumeClaimTemplates`,
an immutable field. A Kustomize post-renderer on the HelmRelease removes both
labels, so chart upgrades apply in place.

## Working in the repo

`direnv allow` loads the dev shell, `KUBECONFIG=.kube/netbird.yaml:.kube/config`,
`BAO_ADDR=https://openbao.luukblankenstijn.nl`, and the state passphrase and S3
credentials from sops. Each OpenTofu root's `.envrc` adds only the secrets that
root needs.

OpenTofu applies are manual, from the operator machine; the NixOS hosts deploy
themselves with comin (see [NixOS hosts](hosts.md#deploying)). CI
(`.github/workflows/check.yml`) runs `nix flake check`, which builds these docs
and evaluates every host, and builds every host's closure (`home-gateway` on
an arm64 runner). It runs only when the flake, `nix/`, `secrets/`,
`.sops.yaml`, the docs or the workflow change. The `flake` job sums up the
others and is the required check on `main`; it passes when they are skipped.

`nix build .#docs` builds this site with `mkdocs build --strict`: a broken link
or a page missing from `nav:` fails the build. `mkdocs serve` from the dev shell
previews it.
