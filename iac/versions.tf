# REQ-001 / T-004 — Spec: specs/design.md (OpenTofu with dmacvicar/libvirt + siderolabs/talos)
terraform {
  required_version = ">= 1.13.0"

  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "0.9.9"
    }
    talos = {
      source  = "siderolabs/talos"
      version = "0.12.0"
    }
    local = {
      source  = "hashicorp/local"
      version = "2.9.1"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
    http = {
      source  = "hashicorp/http"
      version = "3.6.3"
    }
    sops = {
      source  = "carlpett/sops"
      version = "1.4.1"
    }
  }
}

provider "libvirt" {
  uri = var.libvirt_uri
}

# The charts are fetched by URL. Keep the provider away from the user's Helm repositories and
# plugins (~/.config/helm): an entry such as git+https:// (helm-git plugin) breaks the plan.
provider "helm" {
  repository_config_path = "${path.module}/.helm/repositories.yaml"
  repository_cache       = "${path.module}/.helm/cache"
}
