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
  }
}

provider "libvirt" {
  uri = var.libvirt_uri
}
