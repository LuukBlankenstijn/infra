# CI runners

Self-hosted GitHub Actions runners for the repositories of `LuukBlankenstijn`,
with one Nix store that all of them share. They run in namespace `ci`
(`flux/50_apps/ci`); the runner controller is in `arc-systems`
(`flux/20_controllers/arc`).

```mermaid
flowchart LR
  gh[GitHub] -->|job for runs-on: home| listener[listener per repository, arc-systems]
  listener --> runner[runner pod, ci]
  runner -->|socket, untrusted| daemon[nix-daemon, ci]
  runner -.->|read-only| store[(PVC nix-store)]
  daemon --> store
  daemon -->|substitute| caches[cache.nixos.org, niks3]
  runner -->|push from main| niks3[niks3]
```

## Using it

A workflow selects the runners with `runs-on: home`. Nix is already there: do
not add `cachix/install-nix-action` or another installer.

| What | How |
| --- | --- |
| Nix | `nix` on `PATH`, talking to the shared daemon (`NIX_REMOTE=daemon`); flakes enabled. Builds run in the daemon, their outputs appear under the read-only `/nix/store` |
| Sharing builds with other machines | push to niks3 with `Mic92/niks3-action` (only from `main`, see [niks3](niks3.md#pushing)) |
| Other caches (Gradle, cargo, npm) | `actions/cache` in the workflow; GitHub scopes those per repository and branch |
| Root | none: the pod drops all capabilities, so `sudo` and `apt` do not work. Get tools through Nix |

## Runners

The Actions Runner Controller (`gha-runner-scale-set-controller`) creates one
runner pod per job and removes it after the job. GitHub only shares runners
across repositories within an organization, so each repository has its own
scale set: the ResourceSet `runners` (`flux/50_apps/ci/runners.yaml`) turns each
entry of its `inputs` into a HelmRelease `runners-<repo>` of chart
`gha-runner-scale-set`. All of them read the shared values in
`runner-values.yaml` and carry the label `home`.

| Setting | Value |
| --- | --- |
| Image | `ghcr.io/actions/actions-runner`, unchanged |
| Per job | 0.5 CPU and 1 GiB requested, limit 4 CPU and 6 GiB |
| Per repository | at most 2 runners at once |
| All of `ci` | ResourceQuota `ci`: 22 GiB of memory limits, which is the daemon plus two runners |
| User | 1001, no capabilities, no privilege escalation |

The quota caps all runners together; a runner pod that would exceed it is not
created.

A repository gets runners when it is an entry in `inputs`; currently only
`memo`. Each entry runs one idle listener pod in `arc-systems`, and the node
allows 110 pods, so list only repositories that use `runs-on: home`. The
GitHub App is installed on all repositories, so a new one needs only that line.

### GitHub App

The runners register through the GitHub App `luuk-home-runners`, installed on
all repositories of the account with `Administration: write` and
`Metadata: read`; registering a repository-level runner needs the first. Its ID,
installation ID and private key are in `secrets/apps.yaml` (`github_runners`),
copied by `terraform/40_openbao-config` to `secret/ci/github-app`, and read by
the ExternalSecret `github-app`. Anyone with that key can change the settings of
every repository, so it never leaves OpenBao and the `ci` namespace.

### Pull requests from forks

The repositories are public, so a pull request from a fork can run its own
workflow on these runners, inside the home network. Set
**Settings → Actions → General → Require approval for all external
contributors** on public repositories that use `runs-on: home`, and approve such
runs only after reading the workflow.

## The Nix daemon

Deployment `nix-daemon`, one replica, image `nixos/nix`. Its PVC `nix-store`
(100 GiB, `longhorn-single`, no backups) is mounted at `/nix`, so the store,
its database and the GC roots survive restarts. The daemon's socket lives on the
same volume. Runner pods mount `store`, `var/nix/daemon-socket` and
`var/nix/profiles` from it read-only; a Longhorn RWO volume can be mounted by
several pods on the one node.

| Piece | Value |
| --- | --- |
| Build users | `nixbld1` to `nixbld32`, written into `/etc/passwd` and `/etc/group` at start |
| Sandbox | on; the container adds `SYS_ADMIN` and `SYS_CHROOT` for it. Builders run without capabilities, under seccomp, without network |
| Clients | untrusted: they cannot add substituters or import unsigned paths |
| Substituters | `cache.nixos.org` and niks3 (`niks3.niks3.svc`), signed with the niks3 key |
| Parallelism | `max-jobs = 3`, `cores = 4`; container limit 8 CPU and 10 GiB |
| Garbage collection | CronJob `nix-gc`, Sundays at 03:30, deletes everything no GC root or running build uses; also automatic below 10 GiB free, up to 30 GiB free (`min-free`, `max-free`) |
| Configuration | `flux/50_apps/ci/nix.conf`, mounted at `/etc/nix-daemon` (`NIX_CONF_DIR`); a change rolls the daemon |

In the `nixos/nix` image `/etc/passwd`, `/etc/group` and `/etc/nix/nix.conf` are
links into a store path that is not a GC root. The daemon therefore replaces the
first two with regular files and reads its configuration from another directory.
A file mounted at `/etc/nix/nix.conf` would land inside the store, where garbage
collection fails on it with `Device or resource busy`.

`nix-gc` only mounts the daemon's socket; the daemon does the deleting. The
namespace's memory quota (23 GiB) fits the daemon, two runners and this job.

Init container `install-nix` copies the image's Nix into the volume and points
the profile `default` at it, so a new image brings its own Nix and runners use
the same version through `/nix/var/nix/profiles/default/bin`.

## Network

NetworkPolicy `ci` admits no ingress to any pod in the namespace. Egress is
limited to DNS, Traefik (for `cache` and `s3`, which
[resolve to Traefik inside the cluster](../cluster/garage.md#names-inside-the-cluster)),
niks3, and the internet; private ranges (`10/8`, `100.64/10`, `172.16/12`,
`192.168/16`) are excluded, so jobs cannot reach other cluster services. The
policy does not cover the node itself: a job can reach ports that
`home-server` serves on its own addresses, such as Traefik on
`192.168.1.78:443`, the Kubernetes API and kubelet (both authenticated) and
the node's metrics exporters.

## Alerts

`rules/apps.yaml` group `ci`:

| Alert | Fires when |
| --- | --- |
| `NixDaemonDown` | the daemon has no available replica for 10 minutes |
| `NixStoreFull` | `nix-store` is over 95% full for 30 minutes, so garbage collection cannot free enough |
| `NixStoreGCStale` | `nix-gc` has not succeeded for 8 days, or the CronJob is gone |
| `RunnerControllerDown` | the controller in `arc-systems` has no available replica |
| `RunnerListenerMissing` | a scale set stopped reporting `gha_desired_runners`, or none reports |
| `RunnerJobsNotStarting` | a scale set has assigned jobs that are not running for 30 minutes |

The listeners' metrics come from PodMonitor `arc-systems/arc`.
