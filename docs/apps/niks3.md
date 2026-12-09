# niks3 (Nix binary cache)

[niks3](https://github.com/Mic92/niks3) serves the Nix binary cache at
`https://cache.luukblankenstijn.nl`. NARs and narinfos live in the bucket
`niks3` on the in-cluster [Garage](../cluster/garage.md); niks3 keeps track of
what is in it, and of what each path references, in the Postgres database
`niks3`, which its garbage collection works from.

```mermaid
flowchart LR
  gha[GitHub Actions] -->|OIDC, request upload| niks3[niks3]
  gha -->|presigned PUT| s3[s3.luukblankenstijn.nl, bucket niks3]
  niks3 -->|garage.garage.svc:3900| s3
  niks3 --> pg[(Postgres niks3)]
  niks3 -->|sign narinfo| bao[OpenBao transit/niks3]
  nix[Nix clients] -->|narinfo| niks3
  niks3 -.->|307 to presigned NAR| nix
```

| Piece | Where |
| --- | --- |
| Bucket `niks3`, key `niks3` | `terraform/50_garage` |
| Database `niks3` | `terraform/40_databases` |
| `transit` mount | `terraform/40_openbao-config` |
| Signing key, token role, policies, the public key files | `terraform/50_niks3-signing` |
| Chart, secrets, route | `flux/50_apps/niks3/` |

niks3 talks to Garage inside the cluster over plain HTTP; `s3.publicURL` makes
it sign the presigned URLs it hands out for `https://s3.luukblankenstijn.nl`.
Inside the cluster, both public names resolve to the Traefik service
(`cache.override` in `flux/30_config/coredns/custom.yaml`), so pods reach the
cache and Garage without leaving for the edge; outside clients go through the
edge like for every other name.

## Reading

Anyone can read. The bucket is private, so niks3 runs its read proxy: it serves
narinfos itself and answers NAR requests with a `307` to a presigned
`s3.luukblankenstijn.nl` URL that is valid for 15 minutes, so NAR bytes go
straight from Garage to the client.

The public key is `flux/50_apps/niks3/signing/public-key`. No host trusts it
yet; pushers fetch it from `/api/cache-config`.

## Pushing

Pushes come from GitHub Actions through
[`Mic92/niks3-action`](https://github.com/Mic92/niks3-action) and GitHub's OIDC
tokens; no push secret exists anywhere. The `github` provider in the
HelmRelease accepts a token only when all of these match:

| Claim | Allowed |
| --- | --- |
| `repository_owner_id` | `121433746` (`LuukBlankenstijn`, every repository of the account) |
| `ref` | `refs/heads/main` |
| `event_name` | `push`, `workflow_dispatch`, `schedule` |

and grants only the `write` scope. The owner ID instead of the name keeps
access from moving with a renamed or re-registered account. `event_name` keeps
out `pull_request_target` runs, which carry the base branch's `ref`. A workflow
only names the server URL and audience `https://cache.luukblankenstijn.nl`.

Push rights are root on every host that trusts the key: a signed narinfo is
installed without further checks.

## Signing

The Ed25519 key is the transit key `niks3` in OpenBao, not exportable, so the
private half never leaves OpenBao. niks3 starts `/bin/niks3-openbao-signer` from
its image for every narinfo, which calls `transit/sign/niks3` with the token in
`/secrets/signing/token`.

That token comes from the `VaultDynamicSecret` generator `niks3-signer-token`.
External Secrets logs in as the ServiceAccount `niks3-signer` (OpenBao role
`niks3-signer`, policy `niks3-token-issuer`) and creates a token from the token
role `niks3-signer`:

| Property | Value |
| --- | --- |
| Policy | `niks3-signer`: `update` on `transit/sign/niks3`, without `default` |
| TTL | 24 hours, not renewable |
| Parent | none (orphan), so it outlives External Secrets' one-hour login |
| Refresh | a new token every hour |

The Secret is mounted as a whole volume, so the kubelet swaps the file within
about a minute and the signer, which reads it on every request, picks it up
without a restart.

`terraform/50_niks3-signing` writes `public-key` and `signature-name`
(`cache.luukblankenstijn.nl-1`) into `flux/50_apps/niks3/signing/`, where a
`configMapGenerator` turns them into the ConfigMap `niks3-signing` that the
HelmRelease reads. Apply that root before Flux sees `flux/50_apps/niks3`, and
commit the two files it writes.

## Garbage collection

The chart's CronJob runs at 03:00 and removes paths not pushed or referenced for
30 days, and uploads that never completed after six hours. It authenticates with
the API token in `niks3-token`, a random value External Secrets generates once;
that token is never given to a pusher.

## Losing the bucket

Everything in the bucket is rebuilt by CI. Postgres is backed up, so after the
bucket is lost the database still lists every path and niks3 tells pushers
those paths are already there. Drop and recreate the `niks3` database (taint
`postgresql_database.app["niks3"]` in `40_databases`) together with the bucket.

## Alerts

`rules/apps.yaml` group `niks3`: `Niks3Down` (no available replica) and
`Niks3GCStale` (no successful garbage collection for 30 hours). The blackbox
probe of `https://cache.luukblankenstijn.nl/nix-cache-info` feeds
`PublicEndpointDown`; failing signer-token refreshes show as
`ExternalSecretNotSynced`.
