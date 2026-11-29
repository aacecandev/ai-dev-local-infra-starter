# REQ-001, REQ-007 / T-004 — Talos disk image from the Image Factory.
# Blackwell GPUs (RTX 50xx) are supported only by NVIDIA's open kernel modules.
locals {
  gpu_enabled = length(var.gpu_pci_addresses) > 0

  extensions = concat(
    ["siderolabs/qemu-guest-agent"],
    local.gpu_enabled ? [
      "siderolabs/nvidia-open-gpu-kernel-modules-production",
      "siderolabs/nvidia-container-toolkit-production",
    ] : [],
  )
}

resource "talos_image_factory_schematic" "this" {
  schematic = yamlencode({
    customization = {
      systemExtensions = {
        officialExtensions = local.extensions
      }
    }
  })
}

data "talos_image_factory_urls" "this" {
  talos_version     = var.talos_version
  schematic_id      = talos_image_factory_schematic.this.id
  platform          = "metal"
  architecture      = "amd64"
  disk_image_format = "qcow2"
}
