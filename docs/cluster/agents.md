# MCP gateway

AI agents reach the infrastructure through one MCP endpoint,
`http://mcp.peers.luuk.internal:3000/mcp`, reachable only over NetBird. The
phone has its own endpoint on the same gateway,
`http://mcp.peers.luuk.internal:3000/phone/mcp`, see [Phone](#phone). Agents
log in through Authentik in the browser and never see a backend credential: each
MCP server behind the gateway holds its own, delivered from OpenBao by
external-secrets. Everything lives in `flux/80_agents` (namespace `agents`).

```mermaid
flowchart LR
  agent[Agent on an admins device] -->|NetBird, OAuth bearer token| gw[gateway: agentgateway]
  gw -->|JWKS, metadata| ak[Authentik app mcp]
  gw --> ha[home-assistant-mcp] --> HA[home-assistant.svc]
  gw --> gr[grafana-mcp] --> G[grafana.svc]
  gw --> fx[flux-operator-mcp] --> K[Kubernetes API]
  gw --> km[kubernetes-mcp] --> K
  gw --> jm[jmap-mcp] --> ST[Stalwart]
  gw -->|/phone/mcp, NetBird| ph[phone app]
```

The limits below guard against agent mistakes. They are not a security boundary:
an agent on a laptop of an admin also has that admin's `kubectl`.

## Connecting

The repository's `.omp/mcp.json` defines the servers `infra` (`/mcp`) and
`phone` (`/phone/mcp`). Each connection opens the Authentik login in the browser
once (`/mcp reauth <server>` repeats it); the client registers as the
pre-registered public client `mcp`, whose redirect URIs accept any
`http://localhost:<port>/callback` or `http://127.0.0.1:<port>/callback`. Other
MCP clients use the same URLs with client ID `mcp`.

`.omp/config.yml` makes omp ask before `kubernetes_pods_exec`,
`flux_delete_kubernetes_resource` and `flux_suspend_flux_reconciliation`. The
mail tools ask by themselves, see [Mail approvals](#mail-approvals).

## Gateway

Deployment `gateway`, `cr.agentgateway.dev/agentgateway`, config in ConfigMap
`gateway` (simplified `mcp:` form):

| Setting | Value |
| --- | --- |
| Listener | gateway `default`, port 3000; endpoints `/mcp` and `/phone/mcp` |
| Authentication | `mcpAuthentication` with provider `authentik`, issuer `https://auth.luukblankenstijn.nl/application/o/mcp/`, audience and `clientId` `mcp`. Open source Authentik has no dynamic client registration; the gateway answers registration requests with client `mcp` |
| Authorization | `mcpAuthorization`: only tokens whose `groups` contain `infra-admins` see and call tools. The Authentik application is bound to that group too |
| Tool names | `prefixMode: always`: `<target>_<tool>`, targets `homeassistant`, `grafana`, `flux`, `kubernetes`, `mail`, and `phone` on `/phone/mcp` |
| Failing server | `failureMode: failOpen`: its tools are left out and the others keep working; `AgentsUpstreamRejected` reports it, except for the phone |
| Session key | `SESSION_KEY` from `secret/agents/gateway` (`session_key`) |
| Access log | JSON on stdout, one line per MCP request with `gen_ai.tool.name`, `mcp.target` and `user` (the token's `preferred_username`) |
| Metrics | port 15020 `/metrics`, scraped through the pod annotation; readiness on 15021 `/healthz/ready` |

The pod carries label `netbird-peer: mcp`. SidecarProfile `agents/gateway`
injects a NetBird client with setup key `agents/gateway-sidecar` (ephemeral,
auto-group `mcp`, extra DNS label `mcp`), so the gateway is the peer
`mcp.peers.luuk.internal`; policy `admins-to-mcp` lets `admins` reach it. The
sidecar runs as root to create its WireGuard interface, so the pod has no
pod-level `runAsUser`; agentgateway sets its non-root user per container.
The webhook only injects at pod creation: a pod created before the
SidecarProfile existed needs a restart. The
protected-resource metadata names `http://mcp.peers.luuk.internal:3000/mcp`
(and `/phone/mcp` for the phone endpoint, which overrides `mcpAuthentication`
for that), so the gateway must be reached by that name.

## Phone

The Android app [android-remote-control-mcp](https://github.com/danielealbano/android-remote-control-mcp)
runs an MCP server on the phone (peer `haydn_eea`, `10.16.127.112`). It logs in
to NetBird through Authentik, so it is in `admins`; in the dashboard its login
expiration is off and it is added to group `phone` by hand. Policy
`mcp-to-phone` lets the gateway's peer reach it on TCP 8080 only.

App settings: port `8080`, binding address `10.16.127.112`, bearer token on,
OAuth off, tunnel off. The gateway sends the app's bearer token,
`PHONE_MCP_TOKEN` from `secret/agents/phone`. The gateway reaches the phone by
IP, because its container cannot resolve `peers.luuk.internal`; a new peer for
the phone needs the new IP in `gateway.yaml`.

The phone is on its own endpoint because the app supports MCP revisions up to
`2025-11-25`. The gateway offers a client only the revisions every server on an
endpoint supports; on `/mcp` the phone would drop `2026-07-28` and with it the
[mail approvals](#mail-approvals) whenever it is up.

The phone is often unreachable on purpose (server stopped, phone off), so
`AgentsUpstreamRejected` ignores it and no alert watches it. Its tools include
SMS, calls and shell commands, without asking the user.

## MCP servers

NetworkPolicy `upstreams` admits traffic to the MCP servers only from the
gateway. NetworkPolicy `upstream-metrics` also admits namespace `observability`
to port 9090 of `grafana-mcp` and `kubernetes-mcp`, which serves only metrics
and health there. `flux-operator-mcp` serves MCP itself on port 9090, so it is
left out, and its chart's own NetworkPolicy, which admits the whole namespace
`agents`, is off.

The gateway sends each upstream the target's hostname without port as `Host`
(`grafana-mcp.agents.svc`), so a server with a Host allowlist must list that
form.

| Target | Deployment | Credential | Can |
| --- | --- | --- | --- |
| `homeassistant` | `home-assistant-mcp`, `ghcr.io/homeassistant-ai/ha-mcp` (`ha-mcp-web`, port 8086) | Home Assistant long-lived token, `secret/agents/home-assistant` | everything the token's user can: entities, automations, scripts, helpers, dashboards, history. The settings UI is off |
| `grafana` | `grafana-mcp`, `grafana/mcp-grafana` (streamable HTTP, port 8000) | Grafana service account `mcp` (Editor), `secret/agents/grafana`; callers must present `grafana_mcp_token` from `secret/agents/gateway`, which the gateway sends | queries against Mimir and Loki, dashboards, folders, annotations, alert silences. `--disable-write` with exceptions `update_dashboard`, `create_folder`, the annotation tools and `alerting_silences_write`; no datasource or Grafana alert rule changes. `--allowed-hosts` lists `grafana-mcp.agents.svc` with and without port |
| `flux` | HelmRelease `flux-operator-mcp` (port 9090) with chart RBAC off; its ServiceAccount is bound to `view` and to ClusterRole `agents-operator` (`flux-mcp.yaml`): all verbs on core resources except Secrets and `pods/exec`, and on the workload, Flux and operator CRD groups listed there; read-only on CRDs, storage, admission policies and RBAC | none | Flux status, trace, diff, reconcile, suspend, resume; get, apply, patch and delete objects in those groups; logs and events. Secret values are masked. A CRD group missing from `agents-operator` is read-only for agents |
| `kubernetes` | `kubernetes-mcp`, `quay.io/containers/kubernetes_mcp_server` (port 8080) | ServiceAccount `kubernetes-mcp`, ClusterRole `agents-kubernetes-mcp` | only `pods_exec`, `pods_top`, `nodes_top`, `nodes_stats_summary`, `nodes_log`; Secrets denied |
| `mail` | `jmap-mcp`, [`jmap-mcp`](https://github.com/kOlapsis/jmap-mcp) behind its own agentgateway (port 3000) | Stalwart API key of `me@lubla.nl`, `secret/agents/stalwart`; callers must present `mail_mcp_token` from `secret/agents/gateway`, which the gateway sends | that mailbox, its calendars and contacts: search, read, move, folders, drafts, send, Sieve rules, out-of-office. Sending and every permanent or automatic change needs the user's approval |

Dashboards that agents create live in Grafana's database, like those made in
the UI; Grafana keeps a version history per dashboard.

### Mail approvals

jmap-mcp asks the user through MCP elicitation before it sends mail, deletes
permanently, or changes Sieve rules, the out-of-office reply, calendar events or
contacts. The client shows the question, with sender, recipients, subject and
body for a mail. Moving to the trash and writing drafts need no approval.

jmap-mcp accepts a `confirm` argument from clients that cannot ask, which the
agent could set itself. Its agentgateway refuses every call with that argument
and hides `send_permissions`, which would let a sender skip the question. A
client without elicitation can therefore read and draft, but not send.

Elicitation only passes agentgateway on MCP revision `2026-07-28`; for older
clients it drops the capability. The gateway offers that revision only while
every server behind it does, so a server that lacks it turns sending off for
everyone.

jmap-mcp takes a static token only over stdio, so the pod runs agentgateway,
which starts `/jmap/jmap-mcp` per request. An init container copies the binary
from the jmap-mcp image, mounted as an image volume. Attachments over 1 MiB that
are not text or small images cannot be fetched.

agentgateway answers `subscriptions/listen` for a stdio server with 503 instead
of method-not-found, so every modern client session makes the gateway log
`upstream 'mail' failed during fanout` with code 503, although the mail tools
keep working. `AgentsUpstreamRejected` ignores that line and watches the 5xx
responses of the jmap-mcp agentgateway instead, except for
`subscriptions/listen`.

## Admission policies

Two ValidatingAdmissionPolicies apply to every ServiceAccount in `agents`:

| Policy | Effect |
| --- | --- |
| `agents-flux-owned` | denies UPDATE and DELETE of objects whose current labels include `kustomize.toolkit.fluxcd.io/name` or `helm.toolkit.fluxcd.io/name`, naming the owning Kustomization or HelmRelease and telling the agent to change git. Allowed anyway: updates that leave `spec`, `data`, `binaryData` and `stringData` alone apart from `spec.suspend` (reconcile annotations, suspend, resume), rollout restarts (only pod template metadata changes), and an update that sets annotation `agents.luukblankenstijn.nl/flux-override` to a reason different from the one already on the object, so every hotfix needs its own reason. A delete needs the annotation set first |
| `agents-data-deletion` | denies deleting Namespaces, PersistentVolumes, PersistentVolumeClaims, CRDs, CNPG `Cluster`s, `MariaDB`s and Longhorn `Volume`s |

The override is deliberate: a hotfix suspends the owner, then patches with the
annotation. Flux reverts the change once the owner is resumed. Scaling through
the `/scale` subresource carries no labels and is not checked.

## Secrets

| OpenBao path | Keys | Source |
| --- | --- | --- |
| `secret/agents/gateway` | `session_key`, `grafana_mcp_token`, `mail_mcp_token` | generated by `40_openbao-config` |
| `secret/agents/phone` | `token` | the phone app's bearer token, `agents.phone_token` in `secrets/apps.yaml` |
| `secret/agents/home-assistant` | `token` | `agents.home_assistant_token` in `secrets/apps.yaml` |
| `secret/agents/stalwart` | `api_key` | API key of `me@lubla.nl`, created by `50_stalwart-config`; read through SecretStore `stalwart` (role `stalwart-agents`) |
| `secret/agents/grafana` | `token` | service account `mcp` (Editor) and its token, created by `50_grafana-config`; read through SecretStore `grafana` (role `grafana-agents`) |

The Home Assistant token is issued by hand: a long-lived access token named
`mcp-gateway` (Profile → Security), put in `secrets/apps.yaml`, then apply
`40_openbao-config`.

The Stalwart API key has the account's permissions except creating or changing
credentials, so a leaked key cannot make another one that outlives it. To replace
it, run
`tofu apply -replace=restful_operation.mcp_api_key` in `50_stalwart-config`; the
old key stops working at once. External-secrets picks up the new one within an
hour, and `jmap-mcp` needs a restart to read it.

## Alerts

| Alert | Fires when |
| --- | --- |
| `AgentsWorkloadDown` | a Deployment in `agents` has no available replica for 10 minutes, or the gateway's metric is absent |
| `AgentsUpstreamRejected` | the gateway logged `mcp: upstream error` or `failed during fanout` in the last 15 minutes, not for the phone (Loki, `rules/platform-logs.yaml`): a server refused it or is down, and its tools are missing. For `mail`, a 503 counts only from the jmap-mcp agentgateway's own log, for any method but `subscriptions/listen` |

A failing `flux-operator-mcp` HelmRelease raises `FluxResourceNotReady`.
