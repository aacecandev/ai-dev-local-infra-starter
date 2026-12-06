# Troubleshoot Flux (REQ-032)

Find out why something is not deployed: a Kustomization that is not Ready, a HelmRelease that
does not install, an application waiting for another. Commands run from the repository root
with `mise exec -- flux ...` (the pinned Flux CLI) and `kubectl`.

## Prerequisites

- A cluster reachable with `kubectl` ([getting-started.md](getting-started.md)).
- The chain you are looking at: `infra-base`, `infra-platform`, `platform-config`, then one
  Kustomization per application ([flux-layers.md](../architecture/flux-layers.md)). Each one has
  `dependsOn`, `wait: true`, `timeout` 10m (30m for `serving`) and `retryInterval` 1m.

## 1. See what is not Ready

```bash
mise exec -- flux get kustomizations -A --status-selector ready=false
mise exec -- flux get helmreleases -A --status-selector ready=false
mise exec -- flux get sources all -A
```

The same objects, read-only, in the Flux Web UI: `https://flux.ai.local.test` (no login; it
cannot reconcile or suspend, use the CLI for that).

## 2. Read the message

```bash
mise exec -- flux get kustomization myapp
kubectl -n flux-system describe kustomization myapp      # Conditions and Events
kubectl -n myapp describe helmrelease myapp
kubectl -n myapp get events --sort-by=.lastTimestamp | tail -20
```

| Message | Meaning |
| --- | --- |
| `dependency 'flux-system/X' is not ready` | Not a fault of this application: fix `X` first (step 3). It retries every 5 s to 1 m |
| `Health check failed after ...: timeout waiting for ...` | `wait: true`: an object it applied is not healthy. `kubectl -n myapp get pods`, `describe pod`, `logs` |
| `no matches for kind ...` | The CRD is missing: the operator that defines it is in a layer that is not Ready yet, or the manifest is in the wrong layer |
| `kustomize build failed` or `... accumulating resources` | A file listed in `kustomization.yaml` is missing or has a typo. Reproduce locally: `kubectl kustomize kubernetes/apps/myapp` |
| `...namespaces "X" not found` | The namespace is created by another application; see `titanic-code` in `kubernetes/flux/cluster/apps.yaml` (it retries until it exists) |

## 3. Walk the dependency chain

```bash
kubectl -n flux-system get kustomization myapp -o jsonpath='{.spec.dependsOn[*].name}'; echo
```

The order is `infra-base` then `infra-platform` then `platform-config` then the application
and the applications it lists in `kubernetes/flux/cluster/apps.yaml`. Go upstream to the first
Kustomization that is not Ready: that one is the cause, everything below it only waits. A
Kustomization that is Ready but whose application is down: `wait` covers the objects Flux
applies; check the workload itself.

## 4. A HelmRelease that is stuck

```bash
mise exec -- flux get helmrelease myapp -n myapp
kubectl -n myapp describe helmrelease myapp
kubectl -n myapp get helmchart,ocirepository,helmrepository
kubectl -n myapp get pods
```

- `HelmChart ... not ready` or `failed to fetch`: the source cannot be read (wrong `url`,
  `version` or tag that does not exist, registry unreachable). Fix the source object.
- `install retries exhausted` or `upgrade retries exhausted` (`remediation.retries: 3`): fix the
  cause (values, pod errors), then force a new attempt (step 5).
- Values rejected by the chart: the `describe` message names the key; compare with
  `helm show values <chart> --version <v>`.

## 5. Force a reconcile

Flux re-checks on `interval` (30m) and `retryInterval` (1m); a push is picked up by the source.
To skip the wait:

```bash
mise exec -- flux reconcile kustomization flux-system --with-source   # fetch Git, apply the cluster layers
mise exec -- flux reconcile kustomization myapp --with-source
mise exec -- flux reconcile helmrelease myapp -n myapp --force        # retry after exhausted retries
```

`kubectl annotate ... reconcile.fluxcd.io/requestedAt="$(date +%s)" --overwrite` does the same
for objects without a CLI shortcut (for example the
`resourcesetinputprovider` in [serving.md](serving.md)).

Do not `kubectl edit` or `kubectl delete` what Flux applies: the next reconcile reverts or
recreates it. Change Git and push. Never delete a Kustomization that has `prune: true` unless
you want everything it applied deleted, volumes included.

## 6. Logs

```bash
kubectl -n flux-system get pods
kubectl -n flux-system logs deploy/kustomize-controller --tail=100
kubectl -n flux-system logs deploy/helm-controller --tail=100
kubectl -n flux-system logs deploy/source-controller --tail=100
mise exec -- flux logs --level=error --since=15m
mise exec -- flux logs --kind=Kustomization --name=myapp -n flux-system
```

Controllers are installed by the Flux Operator through the `FluxInstance` (`iac/flux.tf`), not
by `flux bootstrap`, so `flux check` can report components differently from a bootstrapped
cluster; trust `kubectl -n flux-system get pods` and `kubectl get fluxinstance -n flux-system`.

## 7. Source not updating

```bash
mise exec -- flux get sources git -A
```

`flux-system` must show the revision of your last push. If it does not, the cluster follows
another repository or branch than the one you pushed: check `flux_repository_url` and
`flux_ref` in `iac/variables.tf` and the value you applied with `mise run tofu:apply`
([vm-infrastructure.md](vm-infrastructure.md)).

## Check it

After the fix and a forced reconcile:

```bash
mise exec -- flux get kustomizations -A       # every line READY True
mise exec -- flux get helmreleases -A         # every line READY True
```

`https://flux.ai.local.test` shows the same state. For a full cluster from scratch see
[create-from-scratch.md](../runbooks/create-from-scratch.md).
