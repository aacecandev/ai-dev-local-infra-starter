# REQ-001 / T-006 — Spec: specs/requirements.md#REQ-001
# Flux Operator and FluxInstance ride in the machine config after Cilium (Flux needs a CNI).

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
    defaults = { status_code = 200, response_body = "kind: Namespace\n      - env:\n        - name: RUNTIME_NAMESPACE\n" }
  }
}

run "flux_after_cilium" {
  command = plan

  assert {
    condition     = [for m in yamldecode(local.manifests_patch).cluster.inlineManifests : m.name] == ["gateway-api-crds", "cilium", "openbao-namespace", "openbao-bootstrap", "flux-operator", "flux-instance", "flux-gpu-settings"]
    error_message = "Flux Operator and FluxInstance must come after Cilium"
  }
  assert {
    condition     = data.http.flux_operator.url == "https://github.com/controlplaneio-fluxcd/flux-operator/releases/download/v0.64.0/install.yaml"
    error_message = "Flux Operator v0.64.0 install manifest"
  }

  assert {
    condition     = strcontains(yamldecode(local.manifests_patch).cluster.inlineManifests[4].contents, "        - name: WEB_SERVER_PORT\n          value: \"0\"\n        - name: RUNTIME_NAMESPACE\n")
    error_message = "REQ-015: the operator's embedded Web UI is off (WEB_SERVER_PORT=0); flux-web serves it"
  }
  assert {
    condition     = local.flux_instance.spec.cluster == { type = "kubernetes", size = "medium" }
    error_message = "REQ-031: Flux controllers use the medium size (concurrency 10, dependency requeue 5s)"
  }
  assert {
    condition     = local.flux_instance.spec.distribution.version == "2.10.x"
    error_message = "Flux distribution follows the flux2 CLI pinned in mise.toml (2.10)"
  }
  assert {
    condition     = local.flux_instance.spec.sync == { kind = "GitRepository", url = "https://github.com/aacecandev/ai-dev-local-infra-starter.git", ref = "refs/heads/main", path = "kubernetes/flux/cluster" }
    error_message = "Flux syncs kubernetes/flux/cluster from the public GitHub repository, main branch, without credentials"
  }
}

run "flux_ref_override" {
  command = plan

  variables {
    flux_ref = "refs/heads/feature/REQ-001-libvirt-vm"
  }

  assert {
    condition     = local.flux_instance.spec.sync.ref == "refs/heads/feature/REQ-001-libvirt-vm"
    error_message = "flux_ref selects the branch Flux syncs"
  }
}

run "rejects_short_ref" {
  command = plan

  variables {
    flux_ref = "main"
  }

  expect_failures = [var.flux_ref]
}

# REQ-007 / T-022 — The infra-gpu layer exists only in GPU mode: OpenTofu adds its Flux
# Kustomization as an inline manifest after the FluxInstance.
run "gpu_layer_only_with_gpu" {
  command = plan

  variables {
    gpu_pci_addresses = ["0000:01:00.0", "0000:01:00.1"]
  }

  assert {
    condition     = [for m in yamldecode(local.manifests_patch).cluster.inlineManifests : m.name] == ["gateway-api-crds", "cilium", "openbao-namespace", "openbao-bootstrap", "flux-operator", "flux-instance", "flux-gpu-settings", "flux-infra-gpu"]
    error_message = "with a GPU the infra-gpu Kustomization comes after the FluxInstance"
  }
  assert {
    condition     = yamldecode(local.flux_manifests[3].contents).spec.path == "./kubernetes/infra-gpu" && yamldecode(local.flux_manifests[3].contents).spec.dependsOn == [{ name = "infra-base" }] && yamldecode(local.flux_manifests[3].contents).spec.sourceRef == { kind = "GitRepository", name = "flux-system" } && yamldecode(local.flux_manifests[3].contents).spec.wait
    error_message = "infra-gpu syncs kubernetes/infra-gpu after infra-base and waits for health"
  }
  assert {
    condition     = yamldecode(local.flux_manifests[3].contents).spec.postBuild.substitute == { GPU_REPLICAS = "4" }
    error_message = "time slicing defaults to 4 replicas, passed to Flux as GPU_REPLICAS"
  }
}

run "gpu_time_slices_override" {
  command = plan

  variables {
    gpu_pci_addresses = ["0000:01:00.0"]
    gpu_time_slices   = 2
  }

  assert {
    condition     = yamldecode(local.flux_manifests[3].contents).spec.postBuild.substitute.GPU_REPLICAS == "2"
    error_message = "gpu_time_slices sets GPU_REPLICAS"
  }
}

run "rejects_zero_time_slices" {
  command = plan

  variables {
    gpu_time_slices = 0
  }

  expect_failures = [var.gpu_time_slices]
}

# REQ-007 / T-026 — The apps layer reads Jupyter's GPU settings from this ConfigMap.
run "gpu_settings_without_gpu" {
  command = plan

  assert {
    condition     = yamldecode(local.flux_manifests[2].contents).metadata == { name = "gpu-settings", namespace = "flux-system" } && yamldecode(local.flux_manifests[2].contents).data == { JUPYTER_RUNTIME_CLASS = "runc", JUPYTER_GPUS = "0", JUPYTER_IMAGE = var.jupyter_image }
    error_message = "without GPU Jupyter runs scipy-notebook with runc and requests no GPU"
  }
}

run "gpu_settings_with_gpu" {
  command = plan

  variables {
    gpu_pci_addresses = ["0000:01:00.0"]
  }

  assert {
    condition     = yamldecode(local.flux_manifests[2].contents).data == { JUPYTER_RUNTIME_CLASS = "nvidia", JUPYTER_GPUS = "1", JUPYTER_IMAGE = "quay.io/jupyter/pytorch-notebook:cuda13-pytorch-2.14.1" }
    error_message = "with GPU Jupyter runs pytorch-notebook (CUDA 13) with the nvidia RuntimeClass and one GPU slice"
  }
}
