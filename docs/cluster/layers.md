# Flux layers

The FluxInstance in `flux/clusters/home/flux-system/` syncs `flux/clusters/home`
from `main`. It pins Flux to an exact version (`2.10.0`); Renovate bumps it from
the `fluxcd/flux2` GitHub releases, without automerge: flux-operator can only
install versions it embeds, so a Flux bump may need a flux-operator bump first. Every numbered directory under `flux/` has one Kustomization there,
with `prune: true`, `wait: true` and ordering only through `dependsOn`:

| Kustomization | Path | Depends on |
| --- | --- | --- |
| `sealed-secrets` | `flux/10_sealed-secrets` | - |
| `controllers` | `flux/20_controllers` | `sealed-secrets` |
| `config` | `flux/30_config` | `controllers` |
| `openbao` | `flux/30_openbao` | `controllers` |
| `services` | `flux/40_services` | `config`, `openbao` |
| `apps` | `flux/50_apps` | `services` |
| `mail` | `flux/55_mail` | `services` |
| `netbird-operator` | `flux/60_netbird-operator` | `apps` |
| `access` | `flux/70_access` | `netbird-operator` |
| `agents` | `flux/80_agents` | `access` |

## Contents

| Layer | Holds |
| --- | --- |
| `10_sealed-secrets` | the sealed-secrets controller (`keyrenewperiod: 0`, see [Secrets](secrets.md#sealedsecrets)) |
| `20_controllers` | cert-manager, CloudNativePG and the Barman Cloud plugin, external-secrets, Longhorn, mariadb-operator, the NVIDIA device plugin, the CSI snapshot controller, Traefik, the [GitHub Actions runner controller](../apps/ci.md) |
| `30_config` | ClusterIssuer `letsencrypt-dns` and the wildcard certificates of `luukblankenstijn.nl` and `lubla.nl`, the CoreDNS name rewrites for [the databases](../databases/postgres.md) and [S3](garage.md#names-inside-the-cluster), Longhorn backup target, recurring jobs and `longhorn-single`, the `infra-admin` ServiceAccount |
| `30_openbao` | [OpenBao](openbao.md) |
| `40_services` | [Postgres](../databases/postgres.md), [MariaDB](../databases/mariadb.md), [Garage](garage.md), the [frpc tunnel](edge.md#the-tunnel), the [Pi tunnel](../apps/home-assistant.md#the-pi-tunnel), [tunnelrs](../apps/tunnelrs.md), the [node exporter](../observability/index.md) |
| `50_apps` | the applications listed on the [home page](../index.md#applications), the [observability stack](../observability/index.md) and its device ingest (TLSOption and CA Secret in namespace `traefik`) |
| `55_mail` | [Stalwart and Bulwark](../apps/mail.md); its own layer so the configuration Job cannot hold up `apps` |
| `60_netbird-operator` | netbird-operator and its API key |
| `70_access` | ClusterProxy `home`, the `admins` ClusterRoleBinding, the Ollama SetupKey and SidecarProfile |
| `80_agents` | the [MCP gateway](agents.md) for AI agents, its MCP servers and admission policies |

## Rules

- Only the directory carries the number. Kustomization names are never renamed:
  a renamed Kustomization is a new object, and the old one prunes everything it
  applied.
- A secret never sits in a layer that depends on the layer consuming it.
- `netbird-operator` comes after `apps` because its API key is only available
  once NetBird runs. Everything that needs the operator's CRDs (ClusterProxy,
  SetupKey, SidecarProfile) lives in `access` or a later layer.
- `access` and `agents` read `SetupKey` health from its `Ready` condition only:
  netbird-operator never advances `status.observedGeneration` after the first
  reconcile, so the default health check would wait forever.
- Layer directories have no `kustomization.yaml`; Flux generates one from every
  manifest below the path. A subdirectory that needs a generator
  (`20_controllers/snapshot-controller`) carries its own.
- HTTP HelmRepositories refresh their index every hour (`interval: 1h`).
  Renovate merges a chart bump as soon as the chart is published; until Flux
  refetches the index, the HelmRelease cannot find that version, fails, and
  holds up its layer and every layer after it. OCI repositories have no index
  and keep `24h`.

## NetworkPolicies

k3s's embedded kube-router enforces them; nix-config's k3s module must not pass
`--disable-network-policy`. A namespace without a policy is open to every pod.
Nothing on `home-server` itself may add native nft rules to the `filter` table's
`FORWARD` chain, as a NetBird client on the host does: iptables then fails with
`cmp sreg undef` when k3s checks its own rules, and k3s crash-loops. NetBird
clients in pods are fine, they have their own network namespace.
Traffic from the node itself (kubelet probes, API server webhooks,
`kubectl port-forward`) is always admitted.

A policy that selects a pod must admit its scrapes too: Prometheus targets are
reached from namespace `observability`. The Longhorn chart ships its own
policies without that rule, so `20_controllers/longhorn/network-policy.yaml`
adds port 9500.

`NetworkPolicyNotEnforced` fires when `alloy-metrics` can open a connection to
`flux-operator-mcp:9090`, which `agents/upstreams` forbids.
