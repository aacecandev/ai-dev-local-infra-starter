# REQ-001, REQ-007 / T-005 — Spec: specs/requirements.md#REQ-001
# Plan-only tests of the Talos machine configuration with mocked providers.

mock_provider "libvirt" {}
mock_provider "talos" {}
mock_provider "local" {}

run "control_plane_config_without_gpu" {
  command = plan

  assert {
    condition     = data.talos_machine_configuration.this.cluster_endpoint == "https://192.168.200.10:6443"
    error_message = "cluster endpoint must be the node IP"
  }
  assert {
    condition     = data.talos_machine_configuration.this.machine_type == "controlplane" && data.talos_machine_configuration.this.kubernetes_version == "1.37.3" && data.talos_machine_configuration.this.talos_version == "v1.14.7"
    error_message = "single control-plane node with Kubernetes 1.37.3 on Talos v1.14.7"
  }
  assert {
    condition     = yamldecode(local.base_patch).cluster.network.cni.name == "none" && yamldecode(local.base_patch).cluster.proxy.disabled == true
    error_message = "no CNI and no kube-proxy (Cilium installs both, T-009)"
  }
  assert {
    condition     = yamldecode(local.base_patch).cluster.allowSchedulingOnControlPlanes == true
    error_message = "single node must be schedulable"
  }
  assert {
    condition     = yamldecode(local.base_patch).machine.install.disk == "/dev/vda"
    error_message = "Talos installs to the VM disk"
  }
  assert {
    condition     = length(data.talos_machine_configuration.this.config_patches) == 2
    error_message = "only base and installer patches without GPU"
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
    condition     = length(data.talos_machine_configuration.this.config_patches) == 3
    error_message = "GPU adds a machine config patch"
  }
  assert {
    condition     = toset([for m in yamldecode(local.gpu_patch).machine.kernel.modules : m.name]) == toset(["nvidia", "nvidia_uvm", "nvidia_drm", "nvidia_modeset"])
    error_message = "GPU patch must load the NVIDIA kernel modules"
  }
}
