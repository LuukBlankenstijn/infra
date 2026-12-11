# Garage (in-cluster S3)

[Garage](https://garagehq.deuxfleurs.fr/) is the S3 store for data that should
not sit in the Hetzner project, whose access key reaches every bucket including
the database backups. It runs in namespace `garage` (`flux/40_services/garage`)
and holds the [niks3](../apps/niks3.md) cache and the [mail](../apps/mail.md) blobs.

| Piece | Value |
| --- | --- |
| Workload | StatefulSet `garage`, one replica, image `dxflrs/garage`, runs as `65534` |
| Storage | PVC `data-garage-0`, 80 Gi, `longhorn-single` (no Longhorn backups); metadata (LMDB, snapshot every 6 hours) and data both on it |
| Layout | one node, zone `home`, capacity 75 GiB, `replication_factor = 1` |
| S3 API | Service `garage:3900`, region `garage`, path-style only; public at `https://s3.luukblankenstijn.nl` |
| Admin API | Service `garage-admin:3903`; also serves `/metrics` without a token |
| Secrets | `GARAGE_RPC_SECRET` and `GARAGE_ADMIN_TOKEN` from `secret/garage/garage` (`40_openbao-config`) |

Nothing in the bucket is irreplaceable: the cache is rebuilt by CI, so the
volume has no backup.

## Access

NetworkPolicy `garage` admits port 3900 from `traefik`, `niks3` and `mail` and port
3903 from `observability`. The admin API has no route; OpenTofu reaches it
through a port-forward, which NetworkPolicies do not filter.

## Names inside the cluster

CoreDNS rewrite `cache.override` (`flux/30_config/coredns/custom.yaml`) answers
`s3.luukblankenstijn.nl` and `cache.luukblankenstijn.nl` with the Traefik
service address inside the cluster. Pods using the public HTTPS URLs therefore
skip the edge and the frp tunnel; TLS still ends at Traefik and presigned URLs
stay valid. The in-cluster blackbox probes of both names take this path, so
they no longer cover the edge and the tunnel; the probes of the other public
names do.

## Buckets and keys

`terraform/50_garage` owns the layout, the buckets, one key per bucket with read
and write on that bucket only, and the KV mount `garage`. Each key is written to
`garage/<namespace>/<consumer>` (`bucket`, `access_key_id`,
`secret_access_key`, `region`, `endpoint` = `garage.garage.svc.cluster.local:3900`)
and read through the namespace's SecretStore `garage` with role
`garage-<namespace>`. A new bucket is one entry in `local.buckets`.

The root needs the admin API on `127.0.0.1:3903`:

```sh
kubectl -n garage port-forward svc/garage-admin 3903 &
tofu -chdir=terraform/50_garage apply
```

The provider reads the admin token from `secret/garage/garage` itself.

## Bootstrap

A fresh Garage has no layout and answers S3 requests with errors until it has
one. The readiness probe only checks the S3 port, so Flux's `services` layer
does not wait on it; `50_garage` assigns the layout (`garage_layout_node`) on its
first apply. Order on a fresh cluster: `40_openbao-config`, Flux `services`,
`50_garage`, then Flux `apps` for the consumers.

## Growing

Raise the PVC request (Longhorn expands online), then `capacity` in
`garage_layout_node.garage_0`, and apply `50_garage`.

## Alerts

`rules/data.yaml` group `garage`: `GarageDown` (no ready replica) and
`GarageVolumeFilling` (PVC over 85 %). The blackbox probe of
`https://s3.luukblankenstijn.nl/` feeds `PublicEndpointDown`.
