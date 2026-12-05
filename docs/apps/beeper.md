# Beeper bridges

The WhatsApp and Signal bridges of the Beeper account
`@luukblankenstijn:beeper.com` run here instead of on Beeper's servers. Beeper
keeps the account, the homeserver and the apps; the bridges hold the logins to
the chat networks and re-encrypt every message for Beeper, so Beeper stores
ciphertext only.

```mermaid
flowchart LR
  phone[Beeper apps] <--> beeper[Beeper homeserver]
  beeper <-->|websocket, opened by the bridge| bridge[mautrix-whatsapp, mautrix-signal]
  bridge <--> network[WhatsApp, Signal]
  bridge --> pg[(Postgres)]
```

## Deployment

`flux/50_apps/beeper`, namespace `beeper`: one Deployment per bridge
(`mautrix-whatsapp`, `mautrix-signal`), one replica, strategy `Recreate`, image
`dock.mau.dev/mautrix/<bridge>`. Beeper accepts one connection per bridge; a
second instance of the same bridge, also one started with `bbctl run` on
another machine, makes the first one exit.

The bridge opens a websocket to
`https://matrix.beeper.com/_hungryserv/luukblankenstijn` and receives everything
over it. In that mode it starts no HTTP listener, so there is no Service, no
ingress and no probe, and the NetworkPolicy `deny-ingress` refuses every
connection into the namespace.

Nothing is stored in the pod. The root filesystem is read-only, `/tmp` is an
`emptyDir` for media conversion, and all state (the chat-network session, the
room mapping, the encryption keys) is in the bridge's Postgres database
`mautrix_<bridge>` (see [Postgres](../databases/postgres.md)), which is in the
Postgres backup. A restore to an older backup can leave encryption sessions out
of step with Beeper; log in to the chat network again if messages stop
decrypting.

## Configuration

The ConfigMap `mautrix-<bridge>` in `flux/50_apps/beeper/<bridge>.yaml` is the
whole `config.yaml`. The bridge runs with `--no-update` and never writes it. It
is the output of `bbctl config --type <bridge> sh-<bridge>` with three changes:

- the database is Postgres;
- logging is JSON on stdout at level `debug`, which the alert
  `BeeperBridgeLoggedOut` needs;
- the secrets are left out and `env_config_prefix: BRIDGE_` makes the bridge read
  them from the environment.

| Variable | From |
| --- | --- |
| `BRIDGE_DATABASE__URI` | ExternalSecret `mautrix-<bridge>-db`, OpenBao `postgres/beeper/mautrix_<bridge>` |
| `BRIDGE_APPSERVICE__AS_TOKEN`, `BRIDGE_APPSERVICE__HS_TOKEN`, `BRIDGE_PROVISIONING__SHARED_SECRET`, `BRIDGE_DOUBLE_PUPPET__SECRETS__BEEPER__COM` | ExternalSecret `mautrix-<bridge>-beeper`, OpenBao `secret/beeper/<bridge>` |

Beeper issues the tokens when the bridge is registered. They are in
`secrets/apps.yaml` under `beeper`, and `terraform/40_openbao-config` copies them
to OpenBao.

The settings shared by both ConfigMaps (everything outside `network`, the
appservice `id` and bot, the command prefix and the pickle key) follow bbctl's
template. After a bbctl release that changes it, compare with
`bbctl config --type <bridge> sh-<bridge>`, which returns the existing
registration.

## Adding a bridge

1. `bbctl login` once, then `bbctl config --type <bridge> -o /tmp/sh-<bridge>.yaml sh-<bridge>`.
   This registers the bridge on the account. Use `config`, not `register`: only
   `config` tells Beeper which network the bridge is for.
2. Put `appservice.as_token` and `appservice.hs_token` from that file in
   `secrets/apps.yaml` as `beeper.<bridge>`, then delete the file.
3. Add `mautrix_<bridge>` to `postgres_databases` in `terraform/40_databases`
   and `"beeper/<bridge>"` to `local.secrets` in `terraform/40_openbao-config`;
   apply both.
4. Copy `flux/50_apps/beeper/signal.yaml` to `<bridge>.yaml`, replace `network`,
   the appservice `id`, bot, command prefix and pickle key with those from the
   generated file, and add the two ExternalSecrets.
5. Add the Deployment to `BeeperBridgeDown` in
   `flux/50_apps/observability/rules/apps.yaml`.

`bbctl delete sh-<bridge>` removes a bridge and its rooms from the account.

## Logging in to a chat network

In a Beeper app, start a chat with `@sh-whatsappbot:beeper.local` or
`@sh-signalbot:beeper.local` and send `login`. The bot answers with a QR code to
scan as a linked device in the WhatsApp or Signal app on the phone. WhatsApp
drops a linked device when the phone has been offline for about two weeks.

## Alerts

| Alert | Fires when |
| --- | --- |
| `BeeperBridgeDown` | a bridge Deployment has no available replica for 10 minutes |
| `BeeperBridgeLoggedOut` | a bridge reported `BAD_CREDENTIALS` or `LOGGED_OUT` for a chat-network login in the last hour |
| `BeeperBridgeWebsocketFlapping` | a bridge lost its websocket to Beeper more than five times in 30 minutes |

The bridges export no metrics; the last two come from their logs.
