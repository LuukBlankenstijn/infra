# Matrix

A Matrix homeserver for one account, `@luuk:luukblankenstijn.nl`, with bridges
that bring WhatsApp and Signal into it. The client is Element X on the phone and
Element on the desktop, with homeserver `luukblankenstijn.nl`.

```mermaid
flowchart LR
  client[Element X, Element] -->|443| traefik[Traefik]
  remote[Other Matrix servers] -->|443| traefik
  traefik --> synapse[Synapse]
  synapse <--> whatsapp[mautrix-whatsapp]
  synapse <--> signal[mautrix-signal]
  whatsapp <--> wa[WhatsApp]
  signal <--> sg[Signal]
```

Everything is in `flux/50_apps/matrix`, namespace `matrix`.

## Synapse

One replica of `ghcr.io/element-hq/synapse`, strategy `Recreate`, started
directly as `python -m synapse.app.homeserver` (UID 991, read-only root
filesystem) with three config files that Synapse merges:

| File | From | Holds |
| --- | --- | --- |
| `config/homeserver.yaml` | ConfigMap `synapse` | everything that is not secret |
| `database/database.yaml` | ExternalSecret `synapse-database`, OpenBao `postgres/matrix/synapse` | the `database` block, `sslmode=verify-full` |
| `secrets/secrets.yaml`, `secrets/signing.key`, `secrets/mas-secret` | ExternalSecret `synapse-secrets`, OpenBao `secret/matrix/synapse` | macaroon, form and registration secrets; the server's signing key; the secret shared with MAS |

`terraform/40_openbao-config` generates all of them. The signing key is the
server's identity towards other servers: it lives in the OpenTofu state and
OpenBao, and must stay the same for the life of the server name.

State is the Postgres database `synapse` (see
[Postgres](../databases/postgres.md)) and the Longhorn volume `media` (50 Gi) on
`/data`, which holds uploaded and bridged media and the cache of remote media;
remote media is dropped after 30 days. The volume is in the daily Longhorn
backup. The original content of a deleted message stays in `event_json` for 30
days after the deletion (`redaction_retention_period`), as long as the Postgres
backups.

### Names and routes

The server name is `luukblankenstijn.nl`. Clients find Synapse through
`/.well-known/matrix/client` on the apex, which points them at
`matrix.luukblankenstijn.nl` (`public_baseurl`). Other servers read
`/.well-known/matrix/server`, which Synapse answers with
`luukblankenstijn.nl:443` (`serve_server_wellknown`), so federation traffic
arrives on the apex. The apex is an A record to the edge (see
[Edge and public ingress](../cluster/edge.md)).

| Route | To |
| --- | --- |
| `matrix.luukblankenstijn.nl`, paths `/_matrix/client/*/login`, `logout` and `refresh` | MAS 8080 |
| `matrix.luukblankenstijn.nl`, paths `/_matrix` and `/_synapse/client` | Synapse 8008 |
| `luukblankenstijn.nl`, paths `/.well-known/matrix` and `/_matrix` | Synapse 8008 |
| `account.luukblankenstijn.nl` | MAS 8080 |

The admin API (`/_synapse/admin`) has no route; use
`kubectl -n matrix port-forward deploy/synapse 8008`.

### Federation

Federation is on and uses port 443 on the apex, so the edge needs no extra
port. Registration is closed, the room directory is not published
to other servers or to guests, and `limit_remote_rooms` refuses joins to rooms
above complexity 5, which keeps very large public rooms from filling the
database and memory. Raise or remove that limit in `homeserver.yaml` to join
such a room.

### Bans from the bridges

Synapse loads the module `bridge_bans.RejectBridgeBans` (`bridge_bans.py` in
ConfigMap `synapse`, on `PYTHONPATH`). It refuses every ban sent by a bridge bot.

mautrix-signal turns the members Signal lists as removed from a group into bans
in the Matrix room, and it does so before loading the group's history. A banned
user cannot join, the bridge has to join a sender to post their old messages,
and it gives up on the rest of that chat at the first refusal. With the ban
refused, a removed member is simply not in the room, and their history loads.
The bridge logs `Failed to update user membership` with `This event is not
allowed in this context` for each refused ban and carries on.

### Login

Synapse does not handle logins itself. They are delegated to the Matrix
Authentication Service (MAS, `flux/50_apps/matrix/mas.yaml`, image
`ghcr.io/element-hq/matrix-authentication-service`): one replica with its own
Postgres database `mas`. Synapse asks MAS whether an access token is valid
(`matrix_authentication_service` in `homeserver.yaml`), and MAS creates users
and devices in Synapse; both use the secret `mas_secret`. When MAS is down no
client can log in or sync. The bridges authenticate to Synapse with their own
tokens and keep working.

| MAS file | From | Holds |
| --- | --- | --- |
| `config/config.yaml` | ConfigMap `mas` | listeners, the Synapse connection, password schemes |
| `database/database.yaml` | ExternalSecret `mas-database`, OpenBao `postgres/matrix/mas` | the `database` block, `ssl_mode: verify-full` |
| `secrets/encryption`, `secrets/rsa.pem`, `secrets/matrix-secret` | ExternalSecret `mas-secrets`, OpenBao `secret/matrix/mas` | the key MAS encrypts its database fields with, its token signing key, the secret shared with Synapse |

`terraform/40_openbao-config` generates them. The encryption key must never
change: MAS cannot read its database without it.

Clients log in on `https://account.luukblankenstijn.nl`, where sessions and
devices can also be reviewed and signed out. A signed-in Element X can sign in
a new device by QR code; Synapse relays that exchange (`msc4108_enabled`,
`msc4388_mode` under `experimental_features`).
Clients that only know the old Matrix login get it from MAS on the three
`login`, `logout` and `refresh` paths.

Bcrypt (scheme 1) is kept for the password hashes that came from Synapse; MAS
rehashes a password with argon2id at the next login.

### Accounts

Registration is closed. An account is created in MAS:

```sh
kubectl -n matrix exec -it deploy/mas -- mas-cli \
  --config=/etc/mas/config/config.yaml --config=/etc/mas/database/database.yaml \
  manage register-user <name>
```

The password of `luuk` is `luuk_password` in OpenBao `secret/matrix/synapse`.
After the first login in Element, set up recovery and store the recovery key in
Vaultwarden; without it a new device cannot read old encrypted messages.

Push notifications go through Element's push gateway and Google, which see that
an event arrived for a device but not its content.

## Bridges

`mautrix-whatsapp` and `mautrix-signal`, one Deployment each, one replica,
strategy `Recreate`, image `dock.mau.dev/mautrix/<bridge>`. A bridge holds the
login to the chat network as a linked device and sees every message in plain
text. Bridged rooms are not encrypted (`encryption.default: false`): Element
flags every message the bridge bot's device encrypts for another user, so the
messages are stored readable in the `synapse` database and its backups.

Synapse pushes events to the bridge over HTTP (Service `mautrix-<bridge>`), and
the bridge calls Synapse's client API. The NetworkPolicies allow into Synapse
only Traefik, the bridges and the metrics scrape, and into a bridge only
Synapse.

### Configuration

The ConfigMap `mautrix-<bridge>` in `flux/50_apps/matrix/<bridge>.yaml` is the
whole `config.yaml`: the bridge's example config (`mautrix-<bridge> -e`) with the
addresses, the Postgres database, JSON logs on stdout at level `debug` (which
`MatrixBridgeLoggedOut` needs), encryption and backfill set. The bridge runs
with `--no-update` and never writes it. Secrets come from the environment
(`env_config_prefix: BRIDGE_`):

| Variable | From |
| --- | --- |
| `BRIDGE_DATABASE__URI` | ExternalSecret `mautrix-<bridge>-db`, OpenBao `postgres/matrix/bridge_<bridge>` |
| `BRIDGE_APPSERVICE__AS_TOKEN`, `BRIDGE_APPSERVICE__HS_TOKEN`, `BRIDGE_ENCRYPTION__PICKLE_KEY`, `BRIDGE_DOUBLE_PUPPET__SECRETS__LUUKBLANKENSTIJN__NL` | ExternalSecret `mautrix-<bridge>-tokens`, OpenBao `secret/matrix/appservices` |

Only `@luuk:luukblankenstijn.nl` may use the bridges (`bridge.permissions`).

Polls depend on `network.extev_polls`. The Signal bridge has it on: a Signal
poll arrives as a poll event, which Element shows with its options and votes.
The WhatsApp bridge has it off and sends a poll as a text message with the
question and the numbered options. The setting only affects polls that arrive
after it is changed; polls bridged before stay text.

### Registration with Synapse

Synapse knows a bridge through an appservice registration file. ExternalSecret
`synapse-appservices` renders four from the same OpenBao path the bridges read
their tokens from, so the tokens cannot differ:

| File | For |
| --- | --- |
| `whatsapp.yaml`, `signal.yaml` | the bridge: its URL, its bot and the user IDs it owns (`@<bridge>_…`) |
| `doublepuppet.yaml` | double puppeting: lets the bridges send as `@luuk` what was sent from the phone app |
| `alerts.yaml` | the user `@alerts` that posts alerts (see [Alerting](../observability/alerting.md#matrix-room)); it has no URL, Synapse sends it nothing |

The rest of a registration (`id`, `url`, the user namespaces) repeats values
from the bridge's config. `mautrix-<bridge> -g -c config.yaml` prints the
registration that config expects; compare after changing the bot name, the
username template or the port. Synapse reads the files at startup only: restart
it after a change.

### History

A Matrix room cannot get messages inserted before existing ones, so history is
loaded once, when the bridge creates the room. `backfill.max_initial_messages`
is 100000 so that everything the chat network hands over at login ends up in
the room. WhatsApp sends its history to a new linked device
(`history_sync.request_full_sync`, limited to the last 365 days by
`full_sync_config.days_limit`); Signal transfers it when
the phone offers to during linking. The bridge drops the history it received
once a chat is loaded, so older messages only come back through a new link:
`delete-all-portals`, `logout`, then `login` again.

Old WhatsApp media that WhatsApp's servers no longer hold is not requested from
the phone automatically (`history_sync.media_requests.auto_request_media:
false`). Each request ends in an edit of the old message, dated at the time of
the request and placed at the end of the room. Thousands of those hide the real
messages behind them: Element stops loading the room and sorts it as active
today. Such media shows as a notice in the chat and has to be viewed in
WhatsApp.

#### A chat that stops partway

The bridge posts a chat's history one message at a time and gives up on the
rest of that chat when Synapse refuses one (`Failed to send forward backfill`
in the bridge log, with the reason). The unposted history stays in the bridge
database, so the load can be repeated once the cause is gone:

| Refusal | Cause | Remedy |
| --- | --- | --- |
| `Cannot join user who was banned` | a sender who was later removed from a Signal group | none needed with the [ban module](#bans-from-the-bridges); for a ban that already exists, unban the user in the room as the bridge bot |
| `M_TOO_LARGE: event too large` | one message above Matrix's 65536-byte event limit | delete that row from `signalmeow_backup_message` (`chat_id` and `message_id` are in the log line); the message stays out of Matrix |

For mautrix-signal, repeat the load by setting `chats_synced` to `false` in
`user_login.metadata` of database `bridge_signal` and deleting the bridge pod.
On start it goes through every chat that still has rows in
`signalmeow_backup_chat` and posts what is missing. Messages that arrived in
the meantime stay where they are, so the reloaded history sits after them in
the room.

### Logging in to a chat network

In Element, start a chat with `@whatsappbot:luukblankenstijn.nl` or
`@signalbot:luukblankenstijn.nl` and send `login`. The bot answers with a QR code
to scan as a linked device in the app on the phone. WhatsApp drops a linked
device when the phone has been offline for about two weeks.

### Adding a bridge

1. Add `bridge_<bridge>` to `postgres_databases` in `terraform/40_databases` and
   `<bridge>_as_token`, `<bridge>_hs_token` and `<bridge>_pickle_key` to
   `random_password.matrix_appservices` in `terraform/40_openbao-config`; apply
   both.
2. Copy `signal.yaml` to `<bridge>.yaml` and replace the config with that
   bridge's example config, changed the same way.
3. Add its two ExternalSecrets, its registration file in `synapse-appservices`
   and the path in `app_service_config_files`.
4. Add the Deployment to `MatrixBridgeDown`.

## Alerts

| Alert | Fires when |
| --- | --- |
| `PublicEndpointDown` | the client API, the federation API, the apex `.well-known` or the MAS discovery document is unreachable from the internet side |
| `SynapseDown` | Synapse has no available replica for 5 minutes |
| `MatrixAuthenticationServiceDown` | MAS has no available replica for 5 minutes |
| `MatrixBridgeDown` | a bridge Deployment has no available replica for 10 minutes |
| `MatrixBridgeLoggedOut` | a bridge reported `BAD_CREDENTIALS` or `LOGGED_OUT` for a chat-network login in the last hour |
| `MatrixBridgeUnreachable` | Synapse failed to deliver events to a bridge more than ten times in 15 minutes |
| `MatrixAlertReceiverDown` | the alert receiver has no available replica for 5 minutes |
| `MatrixAlertDeliveryFailing` | the alert receiver failed to join the room or to post a message in the last 15 minutes |

Synapse exports metrics on port 9000 (`/_synapse/metrics`) and the alert receiver
on port 12345, both scraped through the pod annotation. The bridges export none;
`MatrixBridgeLoggedOut` and `MatrixBridgeUnreachable` come from logs.
