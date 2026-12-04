# REQ-001, REQ-007 / T-004 — Storage, Talos VM and optional GPU passthrough.
locals {
  # "DDDD:BB:SS.F" -> numeric parts for libvirt hostdev addresses.
  gpu_functions = [for a in var.gpu_pci_addresses : {
    domain   = parseint(split(":", a)[0], 16)
    bus      = parseint(split(":", a)[1], 16)
    slot     = parseint(split(".", split(":", a)[2])[0], 16)
    function = parseint(split(".", a)[1], 16)
  }]
}

resource "libvirt_pool" "this" {
  name = var.name
  type = "dir"

  target = {
    path = var.pool_path
  }

  create = {
    build     = true
    start     = true
    autostart = true
  }
}

resource "libvirt_volume" "talos_base" {
  name = "${var.name}-talos-${var.talos_version}-${substr(talos_image_factory_schematic.this.id, 0, 8)}.qcow2"
  pool = libvirt_pool.this.name

  target = {
    format = { type = "qcow2" }
  }

  create = {
    content = {
      url = data.talos_image_factory_urls.this.urls.disk_image
    }
  }
}

resource "libvirt_volume" "node" {
  name          = "${var.name}-node.qcow2"
  pool          = libvirt_pool.this.name
  capacity      = var.disk_gib
  capacity_unit = "GiB"

  target = {
    format = { type = "qcow2" }
  }

  backing_store = {
    path   = libvirt_volume.talos_base.path
    format = { type = "qcow2" }
  }
}

resource "libvirt_domain" "node" {
  name        = "${var.name}-node"
  type        = "kvm"
  vcpu        = var.vcpus
  memory      = var.memory_mib
  memory_unit = "MiB"
  running     = true

  cpu = {
    mode = "host-passthrough"
  }

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
    boot_devices = [{ dev = "hd" }]

    # With a GPU, boot with UEFI (OVMF): SeaBIOS cannot map the large 64-bit BAR of modern
    # GPUs (16 GiB on an RTX 5080) and the VM hangs before Talos starts.
    loader          = local.gpu_enabled ? "${var.ovmf_dir}/OVMF_CODE_4M.fd" : null
    loader_type     = local.gpu_enabled ? "pflash" : null
    loader_readonly = local.gpu_enabled ? "yes" : null
    nv_ram = local.gpu_enabled ? {
      nv_ram   = "/var/lib/libvirt/qemu/nvram/${var.name}-node_VARS.fd"
      template = "${var.ovmf_dir}/OVMF_VARS_4M.fd"
    } : null
  }

  features = {
    acpi = true
  }

  devices = {
    disks = [{
      device = "disk"
      driver = { name = "qemu", type = "qcow2" }
      # File source (not pool/volume): on AppArmor hosts virt-aa-helper only
      # grants read access to the backing image for file-type disks.
      source = {
        file = {
          file = libvirt_volume.node.path
        }
      }
      target = { dev = "vda", bus = "virtio" }
    }]

    # Free page reporting: the guest hands freed pages back to the host, so QEMU's RSS follows
    # real usage instead of the peak. With a GPU (VFIO pins guest memory) it has no effect.
    mem_balloon = {
      model               = "virtio"
      free_page_reporting = "on"
    }

    interfaces = [{
      model  = { type = "virtio" }
      mac    = { address = var.node_mac }
      source = { network = { network = libvirt_network.this.name } }
    }]

    # virtio-serial port for the qemu-guest-agent Talos extension (image.tf);
    # the agent waits for /dev/virtio-ports/org.qemu.guest_agent.0.
    channels = [{
      source = { unix = { mode = "bind" } }
      target = { virt_io = { name = "org.qemu.guest_agent.0" } }
    }]

    consoles = [{
      target = { type = "serial", port = 0 }
    }]

    # GPU functions are bound to vfio-pci at host boot by `mise run gpu:bind`,
    # so libvirt must not detach/reattach them (managed = false).
    hostdevs = local.gpu_enabled ? [for f in local.gpu_functions : {
      managed = false
      subsys_pci = {
        source = {
          address = f
        }
      }
    }] : null
  }
}
