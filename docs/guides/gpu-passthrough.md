# GPU passthrough (optional, REQ-007)

Gives the VM exclusive use of an NVIDIA GPU via VFIO. Optional: the environment works without a GPU.

> **Linux only.** The scripts edit `/etc/initramfs-tools`, so they require a Debian/Ubuntu-based
> host (initramfs-tools). Other distributions (dracut, mkinitcpio) are not supported yet.

## How it works

While bound to `vfio-pci`, the GPU is **not available to the host** (no display output, no CUDA on the host). Unbind to use it on the host again when you are not using the AI environment.

```
gpu:bind  ──reboot──►  GPU on vfio-pci  ──►  TF_VAR_gpu_pci_addresses='[...]' mise run up (checks vfio-pci, OpenTofu attaches the GPU)
gpu:unbind ─reboot──►  GPU on nvidia    ──►  host desktop / CUDA
```

Binding must happen **before** OpenTofu creates the VM: libvirt can only attach a device that the host has already released to `vfio-pci`.

Module load order cannot keep `nvidia` off the GPU (udev loads `nvidia_drm` early and kmod pulls in `nvidia` as a dependency). Instead, `bind` installs an initramfs `init-top` script that sets `driver_override=vfio-pci` on every PCI function of the GPU slot (GPU and its HDMI audio) **before udev starts**, so only `vfio-pci` can claim them. See [kernel VFIO docs](https://docs.kernel.org/driver-api/vfio.html) and [`driver_override`](https://www.kernel.org/doc/Documentation/ABI/testing/sysfs-bus-pci).

## Prerequisites

1. CPU virtualization and IOMMU enabled in the BIOS/UEFI (Intel VT-x + VT-d, or AMD-V + AMD-Vi).
2. IOMMU enabled in the kernel. If `ls /sys/kernel/iommu_groups` is empty, add to `GRUB_CMDLINE_LINUX` in `/etc/default/grub`:
   - Intel: `intel_iommu=on iommu=pt`
   - AMD: `amd_iommu=on iommu=pt`

   then `sudo update-grub && sudo reboot`.
3. The `ovmf` package (`sudo apt install ovmf`): with a GPU the VM boots with UEFI.
4. **A second display adapter for the host** (e.g. the CPU's integrated graphics) if the NVIDIA GPU drives your monitors: after binding, the host cannot use it.

## Commands

| Task | Effect | Needs |
|------|--------|-------|
| `mise run gpu:status` | Shows whether boot config is present and which driver holds each GPU function | nothing (read-only) |
| `mise run gpu:bind` | Writes `/etc/initramfs-tools/scripts/init-top/00_vfio_override`, adds `vfio vfio_iommu_type1 vfio_pci` to `/etc/initramfs-tools/modules`, rebuilds the initramfs | sudo, reboot |
| `mise run gpu:unbind` | Removes both changes and rebuilds the initramfs | sudo, reboot |

`bind` uses the first NVIDIA GPU found. For a specific slot: `scripts/gpu-vfio.sh bind 01:00`.

Both commands are idempotent. They use the same markers as the `bind-gpu-vfio` / `unbind-gpu-vfio` zsh functions from the author's dotfiles, so either tool can undo the other.

## Create the cluster with the GPU

Pass **every function of the GPU slot** (`lspci -D | grep -i nvidia`): the GPU and its HDMI
audio share an IOMMU group and must go together.

```bash
TF_VAR_gpu_pci_addresses='["0000:01:00.0","0000:01:00.1"]' mise run up
```

`up` first checks that every function is on `vfio-pci` and that OVMF is installed. With a GPU,
OpenTofu attaches one `hostdev` per function and boots the VM with **UEFI (OVMF)**: SeaBIOS cannot
map the large 64-bit BAR of modern GPUs (16 GiB on an RTX 5080), so the VM hangs before Talos
starts and `up` fails with `dial tcp 192.168.200.10:50000: connect: no route to host`.

The variable is not stored anywhere: export it in every `mise run up` (or `tofu:apply`).

**GPU mode is fixed when the cluster is created.** It selects the Talos image (with or without the
NVIDIA extensions). Switching it on an existing cluster would make OpenTofu delete the base image
the running VM disk is backed by, and the VM would not boot again. `up` refuses:

```
the cluster was created with gpu_enabled=true, this run asks for false.
GPU mode cannot change on an existing cluster: run 'mise run down', then 'mise run up' in the new mode (cluster data is lost).
```

To switch: `mise run down`, then `mise run up` with or without `TF_VAR_gpu_pci_addresses`.

Check that the VM has it:

```bash
virsh -c qemu:///system dumpxml ai-dev-node | grep -cE "<hostdev"   # one per function
```

## Use the GPU from pods

In GPU mode OpenTofu adds the Flux layer `infra-gpu` (`iac/flux.tf`); without a GPU it does not
exist. The layer (`kubernetes/infra-gpu/`) installs:

| Object | Role |
|--------|------|
| `RuntimeClass nvidia` | Runs containers with the NVIDIA runtime from the Talos `nvidia-container-toolkit` extension |
| `HelmRelease nvidia-device-plugin` | Advertises the GPU to Kubernetes as `nvidia.com/gpu` |
| `ConfigMap device-plugin-config` | Time slicing: one physical GPU is advertised as `gpu_time_slices` units |

Talos labels the node `nvidia.com/gpu.present=true`; the plugin DaemonSet only runs on labelled
nodes.

A pod requests one unit and uses the `nvidia` RuntimeClass:

```yaml
spec:
  runtimeClassName: nvidia
  containers:
    - name: cuda
      image: nvcr.io/nvidia/cuda:12.9.1-base-ubuntu24.04
      command: [nvidia-smi]
      resources:
        limits:
          nvidia.com/gpu: 1
```

**Time slicing** (`gpu_time_slices`, default 4): up to that many pods use the GPU at once,
taking turns. They **share the 16 GiB of GPU memory with no isolation**: one pod can exhaust it
for the others. Change it with:

```bash
TF_VAR_gpu_pci_addresses='[...]' TF_VAR_gpu_time_slices=2 mise run up
mise exec -- kubectl get node ai-dev-node -o jsonpath='{.status.allocatable.nvidia\.com/gpu}'   # 2
```

`up` updates the Flux Kustomization (`talosctl upgrade-k8s`), and the plugin restarts with the new
value (its pods carry the annotation `gpu-time-slices: replicas-<n>`).

**JupyterLab** takes one of these units automatically in GPU mode (T-026): see "Notebooks" in
[vm-infrastructure.md](vm-infrastructure.md).

**Flux substitution in the `apps` layer.** `apps` substitutes `${VAR}` from `gpu-settings` in every
manifest it applies. A manifest that needs a literal `${...}` (a shell script in a ConfigMap,
for example) must carry the annotation `kustomize.toolkit.fluxcd.io/substitute: disabled`;
`$var` without braces is never substituted.

## Verify

After `gpu:bind` and reboot:

```bash
mise run gpu:status
# Boot config for vfio: yes
#   Kernel driver in use: vfio-pci   (for every function of the slot)
```

After `gpu:unbind` and reboot, the driver is `nvidia` (and `snd_hda_intel` for the audio function).

## Troubleshooting

- **`IOMMU is not active`**: see Prerequisites 1–2.
- **Driver still `nvidia` after reboot**: check `lsinitramfs /boot/initrd.img-$(uname -r) | grep vfio_override`; if missing, rerun `gpu:bind`.
- **Black screen after bind**: the GPU was the host's only display. Boot with the integrated GPU (BIOS setting) or `gpu:unbind` from a TTY/SSH session.
- **`up` times out with `no route to host` on port 50000, GPU attached**: the VM did not boot (no DHCP lease in `virsh -c qemu:///system net-dhcp-leases ai-dev`). Check that the domain boots with OVMF (`dumpxml | grep loader`).
- **IOMMU group has other devices**: all devices of the group must be passed through together; `bind` prints the group members.

- **`nvidia.com/gpu` missing on the node**: `mise exec -- kubectl get node ai-dev-node -L nvidia.com/gpu.present` must show `true`, and `mise exec -- kubectl -n nvidia-device-plugin get pods` must be `Running`.
- **First `up` after upgrading from a version where `infra-gpu` lived in `layers.yaml`** fails with `timeout waiting for: [Kustomization/flux-system/infra-gpu status: 'NotFound']`: Flux removed its own copy. Run `up` again; Talos creates the Kustomization.

## Tests

`./tests/specs/req-007-infra-gpu.sh` checks the `infra-gpu` layer; `iac/tests/flux.tftest.hcl` and `iac/tests/talos.tftest.hcl` check that the layer and the node label only exist in GPU mode. `./tests/specs/req-007-gpu-vfio.sh` runs bind/unbind/status against a fake sysroot (it never touches `/etc` or the initramfs).
