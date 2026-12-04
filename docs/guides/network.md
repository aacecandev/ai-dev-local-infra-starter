# Network

How the host, the libvirt network, the Talos node and the cluster are wired, and how a name
like `jupyter.ai.local.test` reaches a pod. Sources: `iac/network.tf`, `iac/vm.tf`,
`iac/cilium-values.yaml`, `kubernetes/infra-base/cilium/lb-ipam.yaml`, `scripts/dns-host.sh`.

## Topology

```mermaid
flowchart TB
  subgraph host["Host"]
    resolved["systemd-resolved<br/>~ai.local.test -> 192.168.200.1"]
    tools["browser, curl, git, kubectl"]
    subgraph br["libvirt network ai-dev (bridge virbr2, NAT)"]
      dnsmasq["dnsmasq 192.168.200.1<br/>DHCP .100-.199, fixed lease .10<br/>*.ai.local.test -> .200 (answered locally)"]
    end
  end
  subgraph vm["VM ai-dev-node (enp1s0, 192.168.200.10)"]
    talos["Talos API :50000<br/>Kubernetes API :6443"]
    cilium["Cilium (CNI, no kube-proxy)<br/>L2 announcements"]
    pods["Pods 10.244.0.0/16<br/>Services 10.96.0.0/12"]
    lb["LoadBalancer IPs .200-.250<br/>Gateway .200"]
  end
  tools --> resolved --> dnsmasq
  tools -->|"192.168.200.10"| talos
  tools -->|"192.168.200.200 (ARP answered by Cilium)"| lb
  lb --> cilium --> pods
  vm -->|"NAT through the host"| internet(("Internet"))
```

## Address plan

| Range / address | Use | Defined in |
|-----------------|-----|------------|
| `192.168.200.0/24` | libvirt NAT network `ai-dev`, bridge `virbr2` | `iac/network.tf` (`network_cidr`) |
| `192.168.200.1` | Host side of the bridge: gateway, DHCP and DNS (dnsmasq) | `iac/network.tf` |
| `192.168.200.10` | Node `ai-dev-node`, fixed DHCP lease for MAC `52:54:00:a1:de:10` | `iac/network.tf`, `iac/vm.tf` |
| `192.168.200.100`-`.199` | DHCP pool (unused by the cluster) | `iac/network.tf` |
| `192.168.200.200`-`.250` | Cilium LoadBalancer IP pool | `kubernetes/infra-base/cilium/lb-ipam.yaml` |
| `192.168.200.200` | Gateway (HTTPS entry point, T-011); `*.ai.local.test` resolves here | `iac/network.tf` (`gateway_host_index`) |
| `10.244.0.0/16` | Pod network (node gets `10.244.0.0/24`), native routing | Talos default, `iac/cilium-values.yaml` |
| `10.96.0.0/12` | Services (`kubernetes` = `10.96.0.1`, DNS = `10.96.0.10`) | Talos default |

The libvirt range avoids the host's existing routes (`192.168.122.0/24`, Docker `172.x`, the
LAN) and the cluster's `10.x` ranges.

## Ports on the node

| Port | Service | Used by |
|------|---------|---------|
| `50000` | Talos API (mutual TLS) | `talosctl`, OpenTofu |
| `6443` | Kubernetes API | `kubectl`, `flux` |
| `7445` (localhost) | KubePrism: local API proxy on every Talos node | Cilium (`k8sServiceHost: localhost`) |

## DNS: host to Gateway

`mise run dns:host` (part of `mise run up`) sets split DNS on the bridge link only:

```mermaid
sequenceDiagram
  participant A as curl on the host
  participant R as systemd-resolved
  participant D as dnsmasq (192.168.200.1)
  participant C as Cilium on the node
  A->>R: jupyter.ai.local.test?
  R->>D: matches ~ai.local.test on virbr2
  D-->>A: 192.168.200.200 (wildcard address=/ai.local.test/)
  A->>C: ARP who-has 192.168.200.200?
  C-->>A: node MAC 52:54:00:a1:de:10 (L2 announcement)
  A->>C: HTTPS to 192.168.200.200:443 -> Gateway -> Service -> Pod
```

Other names (`github.com`, the LAN) keep using the host's normal resolvers: the bridge is not a
default DNS route. The setting is lost when the libvirt network is recreated or the host
reboots; `mise run up` (or `mise run dns:host`) sets it again.

## DNS: inside the cluster

```mermaid
flowchart LR
  pod["Pod"] -->|"10.96.0.10"| coredns["CoreDNS"]
  coredns -->|"*.cluster.local"| k8s["Services / Pods"]
  coredns -->|"forward"| hostdns["Talos host DNS<br/>169.254.116.108"]
  hostdns --> dnsmasq["dnsmasq 192.168.200.1"]
  dnsmasq -->|"*.ai.local.test"| gw["192.168.200.200"]
  dnsmasq -->|"anything else"| up["host upstream resolvers"]
```

Pods resolve `*.ai.local.test` to the Gateway too, so in-cluster clients (Jupyter, Gitea) use
the same HTTPS URLs as the host.

**Every `ai.local.test` query is answered locally** (`local=/ai.local.test/`). The wildcard only
defines an IPv4 address; without `local=`, dnsmasq forwarded the AAAA query upstream, where it
timed out, and systemd-resolved waited about 6 seconds per lookup. Now AAAA gets an immediate
empty answer.

**No DHCP search domain.** The libvirt network has no `<domain>` block on purpose. With it,
dnsmasq handed out `ai.local.test` as search domain; pods use `ndots:5`, so `github.com` was
first tried as `github.com.ai.local.test`, matched the wildcard and went to the Gateway (Flux
could not reach GitHub). A test in `iac/tests/vm.tftest.hcl` keeps the block out.

## Inside the node: Cilium

| Setting | Value | Effect |
|---------|-------|--------|
| kube-proxy | removed (Talos `cluster.proxy.disabled`) | Cilium implements Services in eBPF (`KubeProxyReplacement: True`) |
| Routing | native, `autoDirectNodeRoutes` | Pod traffic is routed, not tunnelled |
| Masquerading | eBPF on `enp1s0` for `10.244.0.0/16` | Pods reach the Internet with the node IP, then the host NATs it |
| LB IPAM + L2 | pool `.200`-`.250`, policy on `^enp` | A `LoadBalancer` Service gets an IP and the node answers ARP for it |
| Gateway API | enabled, `GatewayClass cilium` | HTTPS routing by host name (T-011) |

## Gateway and TLS

`kubernetes/platform-config/gateway/` (T-011):

| Object | Role |
|--------|------|
| `Gateway main` (namespace `gateway`, class `cilium`) | `192.168.200.200` (`lbipam.cilium.io/ips`); listener `https` 443 for `*.ai.local.test`, listener `http` 80 |
| `HTTPRoute https-redirect` | Every HTTP request gets `301` to HTTPS |
| `Certificate wildcard-ai-local-test` | `*.ai.local.test`, issued by the `ClusterIssuer openbao` (OpenBao PKI, local CA), 90 days, renewed 15 days before |
| `HTTPRoute` per service | Attaches to `sectionName: https` from its own namespace: `bao.ai.local.test` -> `openbao:8200`, `s3.ai.local.test` -> `rustfs-io:9000`, `rustfs.ai.local.test` -> `rustfs-console:9001`, `gitea.ai.local.test` -> `gitea-http:3000` |

A new endpoint only needs an `HTTPRoute` like `platform-config/gateway/openbao-route.yaml`; the
wildcard certificate and DNS already cover it. Hosts without a route get `404`.

```bash
curl https://bao.ai.local.test/v1/sys/health      # no -k needed after mise run ca:trust
curl -I http://bao.ai.local.test/                   # 301 to https
```

Browsers: Chrome and Firefox bypass systemd-resolved when secure DNS (DNS over HTTPS) is on, and
keep their own certificate store. See "Chrome / Chromium" in [secrets.md](secrets.md).

## Check it

```bash
mise run dns:status                                   # configured (~ai.local.test on virbr2)
resolvectl query jupyter.ai.local.test                # 192.168.200.200, well under a second
dig +short @192.168.200.1 github.com                  # a public IP, not .200
virsh -c qemu:///system net-dhcp-leases ai-dev        # 192.168.200.10 for the node
mise exec -- kubectl -n kube-system exec ds/cilium -- cilium-dbg status | grep -E 'KubeProxy|Routing'
mise exec -- kubectl get svc -A --field-selector spec.type=LoadBalancer   # IPs from .200-.250
```

## Changing the plan

Every address comes from `network_cidr` and the host indexes in `iac/variables.tf`. If you change
the CIDR, also change the LB pool in `kubernetes/infra-base/cilium/lb-ipam.yaml`. Then run
`mise run up`: the libvirt network is replaced, so the VM must be powered off and on (see
[vm-infrastructure.md](vm-infrastructure.md)).
