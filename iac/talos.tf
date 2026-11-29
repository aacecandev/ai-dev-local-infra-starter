# REQ-001, REQ-007 / T-005 — Talos machine config, bootstrap and client configs.
locals {
  cluster_name     = var.name
  cluster_endpoint = "https://${local.node_ip}:6443"
  secrets_dir      = coalesce(var.secrets_dir, abspath("${path.root}/../.secrets"))

  # No CNI and no kube-proxy: Cilium provides both (T-009).
  base_patch = yamlencode({
    machine = {
      install = {
        disk = "/dev/vda"
      }
    }
    cluster = {
      allowSchedulingOnControlPlanes = true
      network = {
        cni = { name = "none" }
      }
      proxy = { disabled = true }
    }
  })

  # Installer matching the schematic, so upgrades keep the system extensions.
  installer_patch = yamlencode({
    machine = {
      install = { image = data.talos_image_factory_urls.this.urls.installer }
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
  config_patches     = concat([local.base_patch, local.installer_patch], local.gpu_enabled ? [local.gpu_patch] : [])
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
