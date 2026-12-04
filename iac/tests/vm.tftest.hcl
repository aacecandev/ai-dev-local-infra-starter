# REQ-001, REQ-007 / T-004 — Spec: specs/requirements.md#REQ-001, specs/requirements.md#REQ-007
# Plan-only tests with mocked providers: no libvirtd, no network access.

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
mock_provider "local" {}
mock_provider "helm" {}
mock_provider "http" {
  mock_data "http" {
    defaults = { status_code = 200, response_body = "      - env:\n        - name: RUNTIME_NAMESPACE\n" }
  }
}

# OpenTofu cannot resolve computed mock values during plan, so the Image Factory
# URL is only known at apply time; tests assert the inputs instead.
mock_provider "talos" {
  mock_resource "talos_image_factory_schematic" {
    defaults = {
      id = "0123456789abcdef"
    }
  }

  mock_data "talos_image_factory_urls" {
    defaults = {
      urls = {
        disk_image = "https://factory.talos.dev/image/mock/v1.14.7/metal-amd64.qcow2"
      }
    }
  }
}

run "default_network_and_vm_without_gpu" {
  command = plan

  assert {
    # A DHCP search domain plus the wildcard sends every external name with
    # ndots:5 (e.g. github.com.ai.local.test) to the Gateway IP.
    condition     = libvirt_network.this.domain == null
    error_message = "network must not hand out ai.local.test as DHCP search domain"
  }
  assert {
    condition     = contains([for o in libvirt_network.this.dnsmasq_options.option : o.value], "address=/ai.local.test/192.168.200.200")
    error_message = "dnsmasq must resolve *.ai.local.test to the gateway IP"
  }
  assert {
    # Without it dnsmasq forwards AAAA queries for the domain upstream and they time out
    # (systemd-resolved then waits ~6 s per lookup).
    condition     = contains([for o in libvirt_network.this.dnsmasq_options.option : o.value], "local=/ai.local.test/")
    error_message = "dnsmasq must answer every ai.local.test query locally"
  }
  assert {
    condition     = libvirt_network.this.ips[0].dhcp.hosts[0].ip == "192.168.200.10"
    error_message = "node must get a fixed DHCP lease"
  }
  assert {
    condition     = libvirt_domain.node.devices.disks[0].source.volume == null && libvirt_domain.node.devices.disks[0].source.file != null
    error_message = "disk must use a file source: AppArmor (virt-aa-helper) does not allow the backing image of a volume-type disk"
  }
  assert {
    condition     = one([for c in libvirt_domain.node.devices.channels : c.target.virt_io.name if c.target.virt_io != null]) == "org.qemu.guest_agent.0"
    error_message = "VM needs the virtio channel the Talos qemu-guest-agent extension waits for"
  }
  assert {
    condition     = length(coalesce(libvirt_domain.node.devices.hostdevs, [])) == 0
    error_message = "no hostdev without GPU"
  }
  assert {
    condition     = libvirt_domain.node.os.loader == null
    error_message = "without GPU the VM keeps the default BIOS boot"
  }
  assert {
    condition     = !strcontains(talos_image_factory_schematic.this.schematic, "nvidia")
    error_message = "no NVIDIA extensions without GPU"
  }
  assert {
    condition     = libvirt_domain.node.vcpu == 8 && libvirt_domain.node.memory == 24576
    error_message = "default sizing is 8 vCPU / 24 GiB"
  }
  assert {
    # Without it QEMU keeps every page the guest ever touched (host RSS ~15 GiB with ~1 GiB in use).
    condition     = libvirt_domain.node.devices.mem_balloon.model == "virtio" && libvirt_domain.node.devices.mem_balloon.free_page_reporting == "on"
    error_message = "virtio balloon with free page reporting returns freed guest memory to the host"
  }
}

run "gpu_enabled" {
  command = plan

  variables {
    gpu_pci_addresses = ["0000:01:00.0", "0000:01:00.1"]
  }

  assert {
    condition     = length(libvirt_domain.node.devices.hostdevs) == 2
    error_message = "one hostdev per GPU PCI function"
  }
  assert {
    condition     = libvirt_domain.node.devices.hostdevs[1].subsys_pci.source.address.bus == 1 && libvirt_domain.node.devices.hostdevs[1].subsys_pci.source.address.function == 1
    error_message = "PCI address must be parsed into bus/slot/function"
  }
  assert {
    # SeaBIOS cannot map the large 64-bit BAR of modern GPUs (16 GiB on an RTX 5080): the VM
    # hangs before Talos starts and never asks for a DHCP lease.
    condition     = libvirt_domain.node.os.loader == "/usr/share/OVMF/OVMF_CODE_4M.fd" && libvirt_domain.node.os.loader_type == "pflash" && libvirt_domain.node.os.nv_ram.template == "/usr/share/OVMF/OVMF_VARS_4M.fd"
    error_message = "with GPU the VM must boot with UEFI (OVMF)"
  }
  assert {
    condition     = strcontains(talos_image_factory_schematic.this.schematic, "siderolabs/nvidia-open-gpu-kernel-modules-production") && strcontains(talos_image_factory_schematic.this.schematic, "siderolabs/nvidia-container-toolkit-production")
    error_message = "GPU schematic must include NVIDIA open kernel modules and container toolkit"
  }
}

run "rejects_invalid_pci_address" {
  command = plan

  variables {
    gpu_pci_addresses = ["01:00.0"]
  }

  expect_failures = [var.gpu_pci_addresses]
}
