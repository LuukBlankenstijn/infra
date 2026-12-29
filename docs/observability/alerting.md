# Alerting

Alerts go from Mimir's built-in Alertmanager to two places: the Matrix room
`Alerts` and a self-hosted ntfy, which pushes them to the phone. Grafana's own
alerting is not used.

```mermaid
flowchart LR
  rules[PrometheusRule objects] --> alloy[alloy-metrics rule sync]
  alloy --> mruler[Mimir ruler]
  alloy --> lruler[Loki ruler]
  mruler --> am[Mimir Alertmanager]
  lruler --> am
  flux[Flux notification-controller] --> am
  am -->|webhook, token| ntfy[ntfy]
  ntfy -->|WebSocket, mTLS| phone[ntfy app]
  am -->|webhook, basic auth| receiver[matrix-alertmanager-receiver]
  receiver --> room[Matrix room Alerts]
```

## Rules

Every rule is a `monitoring.coreos.com/v1` PrometheusRule. Only the CRDs are
installed (`flux/20_controllers/prometheus-operator-crds`); there is no
Prometheus Operator. `alloy-metrics` loads them into the rulers:

| Component | Picks up | Loads into |
| --- | --- | --- |
| `mimir.rules.kubernetes` | every PrometheusRule without label `rules.luukblankenstijn.nl/backend: loki` | Mimir ruler, namespace `alloy/<namespace>/<name>/<uid>` |
| `loki.rules.kubernetes` | PrometheusRules with that label (LogQL) | Loki ruler |

Mimir keeps the rules in S3 (`luuk-mimir`, prefix `ruler`) and evaluates them
in the same process as the Alertmanager (`-ruler.alertmanager-url=http://127.0.0.1:8080/alertmanager`).
Loki's ruler sends to the same Alertmanager.

| Source | File |
| --- | --- |
| Kubernetes, node and kube-state-metrics rules from kube-prometheus-stack, installed rules-only | `flux/50_apps/observability/rules/kube-prometheus-stack.yaml` |
| Flux, certificates, ingress, OpenBao, external-secrets, device certificates, the iroh relay on the edge, the MCP gateway and its servers, NetworkPolicy enforcement | `rules/platform.yaml` |
| Postgres, MariaDB, Longhorn, Garage, their backups and the weekly restore test | `rules/data.yaml` |
| edge and home-gateway reporting, the printer's access point on home-gateway, disks, GPU, comin, the frp tunnel | `rules/infra.yaml` |
| public endpoints probed from inside the cluster; failed Jobs; Home Assistant, mosquitto, Ollama, tunnelrs, memo, niks3, the CI runners and their Nix daemon, Synapse and Matrix bridge workloads; Stalwart and Bulwark, the mail queue, SMTP2GO relay failures and daily volume, the mail configuration Job | `rules/apps.yaml` |
| bridges losing their chat-network login, Synapse failing to reach a bridge, memo's calendar export to Stalwart failing, from logs | `rules/apps-logs.yaml` (Loki) |
| MCP servers refusing the gateway, from logs, except the phone | `rules/platform-logs.yaml` (Loki) |
| Alertmanager, rulers, ingestion, ntfy, the Matrix alert receiver, Alloy | `rules/meta.yaml` |
| login failures and SSH logins, from logs; `SshLogin` skips logins between `zenbook` (`10.16.240.1`) and `thinkpad` (`10.16.240.92`) over NetBird | `rules/security.yaml` (Loki) |

The kube-prometheus-stack release disables everything but `defaultRules`, drops
the groups for components k3s does not expose separately (etcd, scheduler,
controller-manager, proxy) and those for Prometheus and the operator, and
disables `KubeCPUOvercommit`/`KubeMemoryOvercommit` (always firing on one node),
`CPUThrottlingHigh` and the RAID alerts. `KubeJobFailed` is replaced by one in
`rules/apps.yaml` that ignores a CronJob's failed run once a later run of the
same CronJob succeeded; the upstream rule keeps firing for as long as the failed
Job object exists, and a CronJob keeps its last failed Job until the next failure.

### Labels

Every alert carries:

| Label | Values | Effect |
| --- | --- | --- |
| `severity` | `critical`, `warning`, `info` (Flux events: `error`, `info`) | ntfy priority and repeat interval |
| `group` | `infra`, `platform`, `data`, `apps`, `security`, `meta` | ntfy topic `alerts-<group>` |

Own rules set `group` on the rule group (Mimir) or on each rule (Loki);
kube-prometheus-stack groups get it through `defaultRules.additionalRuleGroupLabels`.
An alert without `group` goes to `alerts-platform`.

## Alertmanager

Mimir runs the Alertmanager in its monolithic process (`-target=all,alertmanager`),
one replica (`-alertmanager.sharding-ring.replication-factor=1`), state on the
Mimir volume under `/data/alertmanager`.

The configuration is not stored through the API. It is the read-only local store
`-alertmanager-storage.local.path=/etc/mimir/alertmanager`, a mount of Secret
`observability/alertmanager-config` whose key `anonymous.yaml` is the tenant's
config. ExternalSecret `alertmanager-config` renders it from
`flux/50_apps/observability/alertmanager/external-secrets.yaml` with the ntfy
token from OpenBao `secret/observability/alertmanager`. Mimir re-reads it every
15 seconds, so a merged change is live without a restart. Mimir logs a warning
that the local store cannot persist state between replicas; with one replica
that is expected.

| Severity | ntfy priority | Repeats while firing | Night 23:00–08:00 (Europe/Amsterdam) |
| --- | --- | --- | --- |
| `critical` | 4 | every 2 h | delivered |
| `warning`, `error` | 4 | every 12 h | held until 08:00 |
| `info` | 2 | every 7 days | delivered |

Resolved notifications are sent at priority 2. Alerts are grouped by
`alertname` and `namespace`, 30 s group wait, 5 min group interval.

Inhibitions: a `critical` alert silences `warning` and `info` alerts with the same
`alertname`, `namespace` and `instance`; a `warning` silences `info` the same way;
kube-prometheus-stack's `InfoInhibitor` silences `info` alerts in its namespace.
`InfoInhibitor`, Flux `info` events and `NodeMemoryMajorPagesFaults` from the
laptops (`host` `zenbook` or `thinkpad`) go to a receiver without integrations.
`Watchdog` goes to the heartbeat (below).

Grafana has the Alertmanager as data source `Alertmanager` (implementation
`mimir`): Alerting → Alert groups and Silences show and change it. Mimir's rules
appear under Alerting → Alert rules through the `Mimir` data source.

To send a test alert:

```sh
kubectl -n observability port-forward sts/mimir 18080:8080 &
curl -XPOST -H 'Content-Type: application/json' \
  http://localhost:18080/alertmanager/api/v2/alerts \
  -d '[{"labels":{"alertname":"Test","group":"meta","severity":"info"},"annotations":{"summary":"test"}}]'
```

## Heartbeat from outside

Everything above runs at home, so a dead home-server or home internet would be
silent. The edge VPS checks from outside. Timer `home-heartbeat-check`
(`nix/hosts/edge/heartbeat.nix`) runs every 5 minutes and asks home four
things:

| Check | Proves |
| --- | --- |
| `https://metrics.luukblankenstijn.nl/alertmanager/api/v2/alerts` lists a firing `Watchdog`, fetched with the edge's client certificate (`cfg.deviceCert`, read through group `device-cert`) | the tunnel, Traefik, Mimir's Alertmanager and the ruler work: kube-prometheus-stack's `Watchdog` always fires, and the Alertmanager drops it minutes after the ruler stops sending it |
| the same URL lists no firing `MatrixAlertReceiverDown`, `MatrixAlertDeliveryFailing` or `AlertmanagerNotificationsFailing` | alerts get from the Alertmanager into the room; these three cannot report through the path they watch, so the edge reads them from the Alertmanager |
| `https://matrix.luukblankenstijn.nl/_matrix/client/versions` answers | Synapse, where the alerts are posted, is up |
| `https://account.luukblankenstijn.nl/.well-known/openid-configuration` answers | MAS is up, without which no client can read the room |

The route for the first two checks is IngressRoute `alertmanager-alerts`
(`flux/50_apps/observability/ingest/ingressroute.yaml`): only `GET` on that one
path, behind TLS option `traefik/device-mtls`.

When a check fails on two runs in a row, the timer posts once, at priority 5, to
a topic on the public `https://ntfy.sh`, naming what failed, and posts again
when all four pass. The topic name is `outside-alert-topic` in
`secrets/edge.yaml`. Subscribe to it in the ntfy app on server
`https://ntfy.sh`; anyone who knows the name can read it, so it is long and
random and the messages say nothing beyond what is unreachable.

It cannot report the edge itself being down. A silence on one of those three
alerts also hides it from the edge.

## Matrix room

`matrix-alertmanager-receiver` (`flux/50_apps/matrix/alerts.yaml`, namespace
`matrix`) takes the Alertmanager's webhook on `/alerts/alerts` (basic auth,
password in OpenBao `secret/matrix/alerts` and `secret/observability/alertmanager`)
and posts one message per alert, and one when it resolves, into the room
`Alerts`. A message shows the severity, the alert name, its `group`, the summary
and the description.

It posts as `@alerts:luukblankenstijn.nl`, the user of the appservice `alerts`
(registration in ExternalSecret `synapse-appservices`, token in OpenBao
`secret/matrix/appservices`), so it needs no login in MAS and keeps working when
MAS is down. The room is unencrypted, not federated, and its ID is in the
receiver's `room-mapping`.

The user and the room were created once with the appservice token, from inside
the Synapse pod: `POST /_matrix/client/v3/register` with type
`m.login.application_service` and username `alerts`, then
`POST /_matrix/client/v3/createRoom` inviting `@luuk:luukblankenstijn.nl`.

## Flux

notification-controller is enabled in the FluxInstance. Provider `alertmanager`
and Alert `alertmanager` in `flux-system`
(`flux/50_apps/observability/flux-notifications`) forward `error` events of the
FluxInstance, the GitRepository, the Kustomizations and the HelmReleases in
`flux-system` as alerts with `group="platform"`. They carry no end time and
resolve after the Alertmanager's `resolve_timeout` of one hour.

Every other Flux object is covered by `FluxResourceNotReady`, which reads
flux-operator's `flux_resource_info` and fires after 15 minutes not ready.

## ntfy

`https://ntfy.luukblankenstijn.nl`, namespace `ntfy` (`flux/50_apps/ntfy`), image
`binwiederhier/ntfy`, SQLite cache and user database on a 1 Gi Longhorn volume,
messages kept 72 hours.

The IngressRoute uses TLS option `traefik/device-mtls`: only clients with a
certificate from the hosts or a phone intermediate get through (see
[Ingest from devices](index.md#ingest-from-devices)). Inside the cluster the
Alertmanager uses Service `ntfy.ntfy.svc` directly.

Access is `deny-all` by default and defined in `server.yml`, rendered by
ExternalSecret `ntfy-config` from OpenBao `secret/ntfy/ntfy`:

| User | Role | Access | Credential |
| --- | --- | --- | --- |
| `luuk` | admin | everything | password `luuk_password` |
| `alertmanager` | user | write-only `alerts-*` | token `alertmanager_token` |

`40_openbao-config` generates the password, its bcrypt hash and the token.
The Alertmanager posts with `?template=alertmanager`; the ConfigMap
`ntfy-templates` overrides ntfy's built-in template of that name so the title
carries a severity marker and the priority follows `severity`. The tag shown in
the notification is fixed per topic.

### Phone setup

1. Bundle the phone certificate as in [Phones](index.md#phones) and import it in
   the ntfy app under Settings → Advanced → Manage certificates.
2. Settings → Manage users: service URL `https://ntfy.luukblankenstijn.nl`,
   user `luuk`, the password from `secret/ntfy/ntfy`.
3. Subscribe to `alerts-infra`, `alerts-platform`, `alerts-data`, `alerts-apps`,
   `alerts-security` and `alerts-meta` on that server.
4. In the ntfy app, Settings → "Keep alerting for highest priority" off.

The Alertmanager sends nothing above priority 4, so the phone's Do Not Disturb
silences all `alerts-*` notifications; critical alerts differ from warnings by
the red marker in the title.

The app keeps a WebSocket open to the server; no Google or ntfy.sh service is
involved.

The phone certificate expires after a year. `PhoneCertificateExpiringSoon` fires
30 days before (warning) and 7 days before (critical), from
x509-certificate-exporter (`flux/50_apps/observability/certificates`) reading
Secret `device-certificates`, which `50_pki` fills with the public certificates
through `secret/observability/device-certificates`. In those last 30 days an
apply of `50_pki` issues a new certificate; bundle and import it again.

## What is collected for the rules

Beyond the jobs in [In-cluster collection](index.md#in-cluster-collection):

| Signal | Source |
| --- | --- |
| Public endpoints and their certificates | Alloy's blackbox exporter, HTTPS probes of Authentik, Vaultwarden, Grafana, Grimmory, Shelfmark, Pingvin Share, NetBird, OpenBao, Longhorn, niks3 (`/nix-cache-info`) and Garage (`s3.luukblankenstijn.nl`, an anonymous request answered `403`), TLS 1.3 probes with certificate verification of `mqtt.luukblankenstijn.nl:443` and of `lubla.nl:443` and `probe.lubla.nl:443` (the apex and the wildcard record; no app answers there, only Traefik's certificate is checked), and TLS handshake probes (no certificate verification) of `sync.luukblankenstijn.nl:22000` and `st-relay.luukblankenstijn.nl:22067` (memo, `MemoTunnelDown`), through public DNS, so through the edge and the tunnel; `job="blackbox"`, `instance=<host>`. The MQTT probe completes the handshake before mosquitto rejects the missing client certificate, so it still measures the served certificate. An HTTPS probe of `https://relay.luukblankenstijn.nl:8443/healthz` reaches the iroh relay on the edge itself, not through the tunnel; `IrohRelayDown` watches it (`instance="relay.luukblankenstijn.nl"`), and `PublicEndpointDown` fires for it as well |
| NetworkPolicy enforcement | a TCP probe from `alloy-metrics` to `flux-operator-mcp.agents.svc.cluster.local:9090` that must fail; `job="network-policy"` |
| zigbee2mqtt connection | `mqtt-exporter` in namespace `home-assistant`, `zigbee2mqtt_bridge_online` from the retained `zigbee2mqtt/bridge/state` |
| frp proxies per name | `frp_server_proxy_counts_detailed{type, name}` from frps; `FrpTunnelDown` watches `http` and `https` |
| Postgres and its backups | PodMonitor `postgres/postgres` (CNPG instance metrics incl. `barman_cloud_*`) |
| MariaDB | mysqld-exporter deployed by mariadb-operator (`spec.metrics.enabled`) |
| MariaDB and Longhorn backup schedule | kube-state-metrics Job and CronJob metrics |
| Longhorn | chart ServiceMonitor |
| OpenBao, external-secrets, Authentik, mariadb-operator, CNPG operator, CoreDNS, the GitHub Actions runner controller and its listeners | ServiceMonitors / PodMonitors |
| comin, disk SMART, GPU on `home-server` | NixOS exporters on the node (`nix/hosts/home-server`), scraped by `alloy-metrics` on ports 4243, 9633 and 9835 |
| The printer's access point | `node_network_up{host="home-gateway", device="uap0"}` from the Pi's Alloy; `PrinterAccessPointDown` |
| comin and frps on `edge`, comin on `home-gateway`; `up{job="node-exporter"}` per host, which `EdgeNotReporting` and `HomeGatewayNotReporting` watch | the host's Alloy (`cfg.services.alloy.scrapeTargets`) |

The probes of `s3.luukblankenstijn.nl` and `cache.luukblankenstijn.nl` run in
the cluster, where CoreDNS answers both names with the Traefik service address,
so for them `PublicEndpointDown` covers Garage, niks3, Traefik and the
certificate, not the edge or the tunnel.
