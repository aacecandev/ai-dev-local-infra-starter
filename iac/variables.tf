variable "libvirt_uri" {
  description = "libvirt connection URI."
  type        = string
  default     = "qemu:///system"
}

variable "name" {
  description = "Prefix for libvirt network, pool, volumes and VM."
  type        = string
  default     = "ai-dev"
}

variable "talos_version" {
  description = "Talos Linux version (REQ-001)."
  type        = string
  # renovate: datasource=github-releases depName=siderolabs/talos
  default = "v1.14.7"
}

variable "kubernetes_version" {
  description = "Kubernetes version (REQ-001)."
  type        = string
  # renovate: datasource=github-releases depName=kubernetes/kubernetes extractVersion=^v(?<version>.+)$
  default = "1.37.3"
}

variable "secrets_dir" {
  description = "Git-ignored directory where kubeconfig and talosconfig are written. Defaults to <repo>/.secrets."
  type        = string
  default     = null
}

variable "domain" {
  description = "DNS domain served by the libvirt dnsmasq. Every *.<domain> name resolves to gateway_ip."
  type        = string
  default     = "ai.local.test"
}

variable "network_cidr" {
  description = "IPv4 CIDR of the libvirt NAT network. Must not overlap host routes or the Kubernetes pod/service CIDRs."
  type        = string
  default     = "192.168.200.0/24"
}

variable "node_host_index" {
  description = "Host index of the node's fixed DHCP lease inside network_cidr."
  type        = number
  default     = 10
}

variable "gateway_host_index" {
  description = "Host index of the Gateway LoadBalancer IP (assigned by Cilium LB IPAM, T-009). Outside the DHCP range."
  type        = number
  default     = 200
}

variable "node_mac" {
  description = "MAC address of the node NIC, bound to the fixed DHCP lease."
  type        = string
  default     = "52:54:00:a1:de:10"
}

variable "vcpus" {
  description = "VM vCPUs."
  type        = number
  default     = 8
}

variable "memory_mib" {
  description = "VM memory in MiB."
  type        = number
  default     = 24576
}

variable "disk_gib" {
  description = "VM system disk size in GiB."
  type        = number
  default     = 100
}

variable "pool_path" {
  description = "Host directory of the libvirt storage pool."
  type        = string
  default     = "/var/lib/libvirt/images/ai-dev"
}

variable "gpu_pci_addresses" {
  description = "Full PCI addresses (lspci -D) of the GPU functions to pass through, already bound to vfio-pci with `mise run gpu:bind` (REQ-007). Empty disables the GPU."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for a in var.gpu_pci_addresses : can(regex("^[0-9a-fA-F]{4}:[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\\.[0-7]$", a))])
    error_message = "Each GPU PCI address must use the full form DDDD:BB:SS.F, e.g. 0000:01:00.0."
  }
}

variable "gpu_time_slices" {
  description = "Time-slicing replicas of the GPU: how many pods can request nvidia.com/gpu at once. They share the GPU memory with no isolation (REQ-007)."
  type        = number
  default     = 4

  validation {
    condition     = var.gpu_time_slices >= 1 && floor(var.gpu_time_slices) == var.gpu_time_slices
    error_message = "gpu_time_slices must be a whole number, at least 1."
  }
}

variable "jupyter_image" {
  description = "JupyterLab image without a GPU (Jupyter Docker Stacks scipy-notebook, T-026)."
  type        = string
  # renovate: image
  default = "quay.io/jupyter/scipy-notebook:2026-12-03"
}

variable "jupyter_gpu_image" {
  description = "JupyterLab image in GPU mode: CUDA build of Jupyter Docker Stacks pytorch-notebook (REQ-007, T-026)."
  type        = string
  # renovate: image
  default = "quay.io/jupyter/pytorch-notebook:cuda13-pytorch-2.14.1"
}

variable "ovmf_dir" {
  description = "Host directory with the OVMF UEFI firmware (Debian/Ubuntu package ovmf), used when a GPU is passed through (REQ-007)."
  type        = string
  default     = "/usr/share/OVMF"
}

variable "flux_repository_url" {
  description = "Public Git repository Flux syncs (REQ-001)."
  type        = string
  default     = "https://github.com/aacecandev/ai-dev-local-infra-starter.git"
}

variable "flux_ref" {
  description = "Git reference Flux syncs, e.g. refs/heads/main or a feature branch to test before merging."
  type        = string
  default     = "refs/heads/main"

  validation {
    condition     = can(regex("^refs/(heads|tags)/.+", var.flux_ref))
    error_message = "flux_ref must be a full reference, e.g. refs/heads/main."
  }
}
