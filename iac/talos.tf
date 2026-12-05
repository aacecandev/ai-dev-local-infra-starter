# REQ-001, REQ-007 / T-005 — Talos machine config, bootstrap and client configs.
locals {
  cluster_name     = var.name
  cluster_endpoint = "https://${local.node_ip}:6443"
  secrets_dir      = coalesce(var.secrets_dir, abspath("${path.root}/../.secrets"))

  # Talos 1.14 generates a multi-document config: each feature is a document that
  # is patched, or removed with `$patch: delete`. v1alpha1 cluster fields conflict.
  base_patch_docs = [
    # No CNI and no kube-proxy: Cilium provides both (T-009).
    { apiVersion = "v1alpha1", kind = "KubeFlannelCNIConfig", "$patch" = "delete" },
    { apiVersion = "v1alpha1", kind = "KubeProxyConfig", "$patch" = "delete" },
    {
      # Single node: run workloads on the control plane and let it announce LoadBalancers.
      apiVersion = "v1alpha1"
      kind       = "KubeNodeConfig"
      taints     = { "node-role.kubernetes.io/control-plane" = { "$patch" = "delete" } }
      # nvidia.com/gpu.present: the NVIDIA device plugin DaemonSet only runs on labelled nodes (REQ-007).
      labels = merge(
        { "node.kubernetes.io/exclude-from-external-load-balancers" = { "$patch" = "delete" } },
        local.gpu_enabled ? { "nvidia.com/gpu.present" = "true" } : {},
      )
    },
  ]
  base_patch = join("---\n", [for d in local.base_patch_docs : yamlencode(d)])

  # Without the KubeProxyConfig document Talos still renders kube-proxy; the
  # v1alpha1 switch (allowed once that document is gone) turns it off.
  proxy_patch = yamlencode({ cluster = { proxy = { disabled = true } } })

  # REQ-025 / T-066: the nodes (containerd) trust the local CA, so pods pull images from
  # harbor.ai.local.test, whose certificate the OpenBao issuer signs with that CA.
  trusted_roots_patch = yamlencode({
    apiVersion   = "v1alpha1"
    kind         = "TrustedRootsConfig"
    name         = "local-ca"
    certificates = file("${local.secrets_dir}/ca.crt")
  })

  # One document: Talos requires provisioning.diskSelector.match in every
  # UnattendedInstallConfig patch. The installer matches the schematic, so
  # upgrades keep the system extensions.
  install_doc = {
    apiVersion   = "v1alpha1"
    kind         = "UnattendedInstallConfig"
    installer    = { image = data.talos_image_factory_urls.this.urls.installer }
    provisioning = { diskSelector = { match = "disk.dev_path == \"/dev/vda\"" } }
  }
  install_patch = yamlencode(local.install_doc)

  # Cilium and its Gateway API CRDs (cilium.tf), applied by Talos as soon as the
  # API server is up, so the node turns Ready inside the same apply. CRDs first.
  # Flux (flux.tf) comes last: its controllers need the CNI.
  manifests_patch = yamlencode({
    cluster = {
      inlineManifests = concat([
        { name = "gateway-api-crds", contents = data.http.gateway_api_crds.response_body },
        { name = "cilium", contents = data.helm_template.cilium.manifest },
      ], local.openbao_manifests, local.flux_manifests)
    }
  })

  # NVIDIA open kernel modules shipped by the GPU schematic (REQ-007).
  gpu_patch = yamlencode({
    machine = {
      kernel = {
        modules = [for m in ["nvidia", "nvidia_uvm", "nvidia_drm", "nvidia_modeset"] : { name = m }]
      }
      sysctls = {
        "net.core.bpf_jit_harden" = "1"
      }
    }
  })
}

resource "talos_machine_secrets" "this" {
  talos_version = var.talos_version
}

data "talos_machine_configuration" "this" {
  cluster_name       = local.cluster_name
  cluster_endpoint   = local.cluster_endpoint
  machine_type       = "controlplane"
  machine_secrets    = talos_machine_secrets.this.machine_secrets
  talos_version      = var.talos_version
  kubernetes_version = var.kubernetes_version
  config_patches     = concat([local.base_patch, local.proxy_patch, local.trusted_roots_patch, local.install_patch, local.manifests_patch], local.gpu_enabled ? [local.gpu_patch] : [])
}

data "talos_client_configuration" "this" {
  cluster_name         = local.cluster_name
  client_configuration = talos_machine_secrets.this.client_configuration
  endpoints            = [local.node_ip]
  nodes                = [local.node_ip]
}

# The VM boots Talos in maintenance mode; the first apply is insecure, later ones use the client certs.
resource "talos_machine_configuration_apply" "node" {
  client_configuration        = talos_machine_secrets.this.client_configuration
  machine_configuration_input = data.talos_machine_configuration.this.machine_configuration
  node                        = local.node_ip

  depends_on = [libvirt_domain.node]
}

resource "talos_machine_bootstrap" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.node_ip

  depends_on = [talos_machine_configuration_apply.node]
}

resource "talos_cluster_kubeconfig" "this" {
  client_configuration = talos_machine_secrets.this.client_configuration
  node                 = local.node_ip

  depends_on = [talos_machine_bootstrap.this]
}

resource "local_sensitive_file" "kubeconfig" {
  filename        = "${local.secrets_dir}/kubeconfig"
  content         = talos_cluster_kubeconfig.this.kubeconfig_raw
  file_permission = "0600"
}

resource "local_sensitive_file" "talosconfig" {
  filename        = "${local.secrets_dir}/talosconfig"
  content         = data.talos_client_configuration.this.talos_config
  file_permission = "0600"
}
