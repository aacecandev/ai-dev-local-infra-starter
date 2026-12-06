# Add a service or application with Flux (REQ-032)

Deploy your own application in the cluster the way the repository deploys MLflow, Gitea or
Homepage: manifests under `kubernetes/apps/myapp/`, one Flux `Kustomization` for it, an HTTPS
address on `*.ai.local.test` and a button on the start page.

## Prerequisites

- A running cluster ([getting-started.md](getting-started.md)) synced from **your fork**
  (`flux_repository_url` and `flux_ref` in `iac/variables.tf`; see
  [vm-infrastructure.md](vm-infrastructure.md)). Flux only applies what is pushed to that branch.
- `mise` installed: `mise exec -- flux` and `mise exec -- kubectl` use the pinned versions.
- Background: [flux-layers.md](../architecture/flux-layers.md) explains why each application has
  its own Kustomization.

## 1. Create the directory

Copy the layout of `kubernetes/apps/mlflow/` (a Helm chart) or `kubernetes/apps/homepage/` (plain
manifests): `namespace.yaml`, the workload, `httproute.yaml` and a `kustomization.yaml` that lists
them.

`kubernetes/apps/myapp/namespace.yaml` (the `restricted` label is what every application uses):

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: myapp
  labels:
    pod-security.kubernetes.io/enforce: restricted
```

## 2. Declare the workload

**Option A, a Helm chart from a HelmRepository** (as `kubernetes/apps/mlflow/`):

```yaml
# helmrepository.yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: HelmRepository
metadata:
  name: myapp
  namespace: myapp
spec:
  interval: 12h
  url: https://charts.example.com
---
# helmrelease.yaml
apiVersion: helm.toolkit.fluxcd.io/v2
kind: HelmRelease
metadata:
  name: myapp
  namespace: myapp
spec:
  interval: 30m
  chart:
    spec:
      chart: myapp
      version: 1.2.3
      sourceRef:
        kind: HelmRepository
        name: myapp
  install:
    remediation:
      retries: 3
  upgrade:
    remediation:
      retries: 3
  values: {}
```

**Option B, a chart in an OCI registry** (as `kubernetes/apps/gitea/ocirepository.yaml`): the
`HelmRelease` points at an `OCIRepository` with `chartRef` instead of `chart.spec`:

```yaml
apiVersion: source.toolkit.fluxcd.io/v1
kind: OCIRepository
metadata:
  name: myapp
  namespace: myapp
spec:
  interval: 1h
  layerSelector:
    mediaType: application/vnd.cncf.helm.chart.content.v1.tar+gzip
    operation: copy
  ref:
    tag: 1.2.3
  url: oci://registry.example.com/charts/myapp
```

In the `HelmRelease` replace the `chart:` block with:

```yaml
  chartRef:
    kind: OCIRepository
    name: myapp
```

**Option C, plain manifests**: a `Deployment` and `Service` as in
`kubernetes/apps/homepage/deployment.yaml`. Pin the image by version and digest.

## 3. Size it

Set `resources` on every container, like `kubernetes/apps/homepage/deployment.yaml`: a small CPU
and memory request and a memory limit, no CPU limit:

```yaml
resources:
  requests: {cpu: 20m, memory: 128Mi}
  limits: {memory: 512Mi}
```

For a chart, set the same keys under `values:` (the key names are the chart's). Under the
`restricted` namespace label also set `runAsNonRoot`, `seccompProfile: RuntimeDefault`,
`allowPrivilegeEscalation: false` and `capabilities.drop: [ALL]`, as Homepage does, or the pod
is rejected.

## 4. Expose it with HTTPS

The Gateway `main` in `kubernetes/platform-config/gateway/gateway.yaml` listens on port 443 for
`*.ai.local.test` and terminates TLS with the wildcard certificate `wildcard-ai-local-test`
(issued by the OpenBao CA, `certificate.yaml` in the same directory). dnsmasq resolves the
wildcard to `192.168.200.200` ([network.md](network.md)). So you only add an `HTTPRoute`; no
certificate and no DNS record:

```yaml
# httproute.yaml
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: myapp
  namespace: myapp
spec:
  parentRefs:
    - name: main
      namespace: gateway
      sectionName: https
  hostnames:
    - myapp.ai.local.test
  rules:
    - backendRefs:
        - name: myapp      # the Service of your app
          port: 80
```

If the app checks the `Host` header or the origin (MLflow does), allow
`myapp.ai.local.test` in its settings; see the `MLFLOW_SERVER_ALLOWED_HOSTS` comment in
`kubernetes/apps/mlflow/helmrelease.yaml`.

## 5. List the files in the app's kustomization

`kubernetes/apps/myapp/kustomization.yaml`:

```yaml
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - namespace.yaml
  - helmrepository.yaml
  - helmrelease.yaml
  - httproute.yaml
```

## 6. Register the application with Flux

Two edits; the spec tests check that both lists match.

1. `kubernetes/apps/kustomization.yaml`: add `  - myapp` under `resources:`. Flux does not
   reconcile this file; it is the list the tests read.
2. `kubernetes/flux/cluster/apps.yaml`: add an input to the ResourceSet `apps`. The Flux Operator
   generates a `Kustomization` named `myapp` with path `./kubernetes/apps/myapp`, and it always
   waits for `platform-config`. List in `dependsOn` only the applications yours needs:

```yaml
    - name: myapp
      dependsOn: [mlflow]   # [] if it needs nothing besides platform-config
```

The generated Kustomization waits for health (`wait: true`) for `10m`. A slow first start (image
builds, large downloads) needs more: add `timeout: 30m` to the input, as `serving` does.

## 7. Add a button to Homepage

Add an entry to `kubernetes/apps/homepage/config/services.yaml` in the group that fits
(Platform, Data or ML):

```yaml
- ML:
    - MyApp:
        href: https://myapp.ai.local.test
        description: What it does
```

`tests/specs/req-018-homepage.sh` fails when a hostname exposed by an `HTTPRoute` has no button.
The ConfigMap name has a hash suffix, so the Homepage pod rolls out by itself.

## 8. Commit and push to your fork

```bash
git add kubernetes/apps
git commit -m "feat(myapp): deploy myapp"
git push origin <your-branch>
```

Flux pulls the branch you gave as `flux_ref`. If you work on another branch, merge it or point
`flux_ref` at it (`mise run tofu:apply -- -var flux_ref=refs/heads/<branch>`).

## Check it

```bash
mise exec -- flux reconcile kustomization flux-system --with-source   # fetch the push now
mise exec -- flux get kustomizations myapp                  # READY True
mise exec -- flux get helmreleases -n myapp                 # READY True (Option A or B)
mise exec -- kubectl -n myapp get pods
curl -s -o /dev/null -w '%{http_code}\n' https://myapp.ai.local.test
```

The host must trust the local CA (`mise run ca:trust`). Open `https://home.ai.local.test`: the
new button is there. If something is not Ready, follow [troubleshoot-flux.md](troubleshoot-flux.md).
