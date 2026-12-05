# REQ-001, REQ-007 / T-005 — Spec: specs/requirements.md#REQ-001
# Plan-only tests of the Talos machine configuration with mocked providers.

mock_provider "libvirt" {}
mock_provider "sops" {
  mock_data "sops_file" {
    defaults = { data = { data = "bW9jaw==" } }
  }
}

# CI has no .secrets/: read the CA certificate from a fixture.
variables {
  secrets_dir = "tests/fixtures/.secrets"
}
mock_provider "talos" {}
mock_provider "local" {}
mock_provider "helm" {}
mock_provider "http" {
  mock_data "http" {
    defaults = { status_code = 200, response_body = "      - env:\n        - name: RUNTIME_NAMESPACE\n" }
  }
}

run "control_plane_config_without_gpu" {
  command = plan

  assert {
    condition     = !contains(keys(local.base_patch_docs[2].labels), "nvidia.com/gpu.present")
    error_message = "no GPU label without GPU"
  }

  # REQ-025 / T-066: containerd pulls from harbor.ai.local.test, signed by the local CA.
  assert {
    condition     = yamldecode(local.trusted_roots_patch).kind == "TrustedRootsConfig" && yamldecode(local.trusted_roots_patch).certificates == file("tests/fixtures/.secrets/ca.crt") && contains(data.talos_machine_configuration.this.config_patches, local.trusted_roots_patch)
    error_message = "nodes must trust the local CA (TrustedRootsConfig)"
  }

  assert {
    condition     = data.talos_machine_configuration.this.cluster_endpoint == "https://192.168.200.10:6443"
    error_message = "cluster endpoint must be the node IP"
  }
  assert {
    condition     = data.talos_machine_configuration.this.machine_type == "controlplane" && data.talos_machine_configuration.this.kubernetes_version == "1.37.3" && data.talos_machine_configuration.this.talos_version == "v1.14.7"
    error_message = "single control-plane node with Kubernetes 1.37.3 on Talos v1.14.7"
  }
  # Talos 1.14 multi-document config: features are documents, patched or deleted ($patch: delete).
  assert {
    condition     = contains(local.base_patch_docs, { apiVersion = "v1alpha1", kind = "KubeFlannelCNIConfig", "$patch" = "delete" }) && contains(local.base_patch_docs, { apiVersion = "v1alpha1", kind = "KubeProxyConfig", "$patch" = "delete" })
    error_message = "no CNI and no kube-proxy (Cilium installs both, T-009)"
  }
  assert {
    # Deleting KubeProxyConfig alone still renders the kube-proxy manifest.
    condition     = yamldecode(local.proxy_patch).cluster.proxy.disabled == true && contains(data.talos_machine_configuration.this.config_patches, local.proxy_patch)
    error_message = "kube-proxy must be disabled explicitly (cluster.proxy.disabled)"
  }
  assert {
    condition     = one([for d in local.base_patch_docs : d.taints if d.kind == "KubeNodeConfig"])["node-role.kubernetes.io/control-plane"]["$patch"] == "delete"
    error_message = "single node must be schedulable (control-plane NoSchedule taint removed)"
  }
  assert {
    condition     = one([for d in local.base_patch_docs : d.labels if d.kind == "KubeNodeConfig"])["node.kubernetes.io/exclude-from-external-load-balancers"]["$patch"] == "delete"
    error_message = "node must not be excluded from LoadBalancer announcements (Cilium L2, T-009)"
  }
  assert {
    condition     = local.install_doc.kind == "UnattendedInstallConfig" && local.install_doc.provisioning.diskSelector.match == "disk.dev_path == \"/dev/vda\""
    error_message = "Talos installs to the VM disk"
  }
  assert {
    # Talos requires provisioning.diskSelector.match in every UnattendedInstallConfig patch.
    condition     = contains(keys(local.install_doc.installer), "image") && !strcontains(local.base_patch, "UnattendedInstallConfig")
    error_message = "disk selector and installer image must be in one UnattendedInstallConfig document"
  }
  assert {
    condition     = !strcontains(local.base_patch, "allowSchedulingOnControlPlanes") && !strcontains(local.base_patch, "cluster:")
    error_message = "v1alpha1 cluster fields conflict with the Talos 1.14 documents"
  }
  assert {
    condition     = length(data.talos_machine_configuration.this.config_patches) == 5
    error_message = "only base, proxy, trusted roots, install and manifests patches without GPU"
  }
  assert {
    condition     = local_sensitive_file.kubeconfig.file_permission == "0600" && local_sensitive_file.talosconfig.file_permission == "0600"
    error_message = "kubeconfig and talosconfig must be private"
  }
  assert {
    condition     = endswith(local_sensitive_file.kubeconfig.filename, ".secrets/kubeconfig") && endswith(local_sensitive_file.talosconfig.filename, ".secrets/talosconfig")
    error_message = "client configs are written to the git-ignored .secrets/ directory"
  }
}

run "gpu_loads_nvidia_modules" {
  command = plan

  variables {
    gpu_pci_addresses = ["0000:01:00.0"]
  }

  assert {
    condition     = length(data.talos_machine_configuration.this.config_patches) == 6
    error_message = "GPU adds a machine config patch"
  }
  assert {
    condition     = toset([for m in yamldecode(local.gpu_patch).machine.kernel.modules : m.name]) == toset(["nvidia", "nvidia_uvm", "nvidia_drm", "nvidia_modeset"])
    error_message = "GPU patch must load the NVIDIA kernel modules"
  }
  assert {
    # The nvidia-device-plugin DaemonSet only runs on nodes with this label (or NFD labels).
    condition     = local.base_patch_docs[2].labels["nvidia.com/gpu.present"] == "true"
    error_message = "GPU node must carry nvidia.com/gpu.present=true"
  }
}
