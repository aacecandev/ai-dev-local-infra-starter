#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # assertions (and the S/M paths they use) are single-quoted on purpose and evaluated by t()
# REQ-007 / T-003 — Spec: specs/requirements.md#REQ-007
# Exercises gpu-vfio.sh bind/unbind/status against a fake sysroot: never touches /etc or the initramfs.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/root/etc/initramfs-tools" "$tmp/sys/kernel/iommu_groups/16" \
         "$tmp/sys/bus/pci/devices/0000:01:00.0/iommu_group/devices"
touch "$tmp/sys/bus/pci/devices/0000:01:00.0/iommu_group/devices/0000:01:00.0"
printf 'existing_module\n' > "$tmp/root/etc/initramfs-tools/modules"
cat > "$tmp/lspci" <<'L'
#!/usr/bin/env bash
case "$*" in
  "-nn -d 10de:") echo "01:00.0 VGA compatible controller [0300]: NVIDIA Corporation GB203 [10de:2c02]";;
  "-D -s 01:00") printf '0000:01:00.0 VGA\n0000:01:00.1 Audio\n';;
  "-nnk -s 01:00") printf '01:00.0 VGA NVIDIA\n\tKernel driver in use: nvidia\n';;
esac
L
chmod +x "$tmp/lspci"
export GPU_VFIO_ROOT="$tmp/root" GPU_VFIO_SYSFS="$tmp/sys" GPU_VFIO_SUDO="" \
       GPU_VFIO_UPDATE_INITRAMFS="touch $tmp/initramfs-rebuilt" GPU_VFIO_LSPCI="$tmp/lspci"
S="$tmp/root/etc/initramfs-tools/scripts/init-top/00_vfio_override"
M="$tmp/root/etc/initramfs-tools/modules"
G=scripts/gpu-vfio.sh
fail=0
t() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

$G bind >/dev/null
t "bind auto-detects slot and overrides both functions" 'grep -q "for dev in 0000:01:00.0 0000:01:00.1;" "$S"'
t "init-top script is executable"                      '[[ -x "$S" ]]'
t "vfio modules added to initramfs list"               'grep -qx vfio_pci "$M"'
t "existing modules preserved"                         'grep -qx existing_module "$M"'
t "initramfs rebuilt on bind"                          '[[ -e $tmp/initramfs-rebuilt ]]'
$G bind >/dev/null
t "bind twice keeps a single vfio block"               '[[ $(grep -c "^# >>> dotfiles:vfio >>>" "$M") == 1 ]]'
t "status reports configured"                          '$G status | grep -q "Boot config for vfio: yes"'

rm -f "$tmp/initramfs-rebuilt"
$G unbind >/dev/null
t "unbind removes init-top script"                     '[[ ! -e "$S" ]]'
t "unbind restores module list"                        '[[ $(cat "$M") == existing_module ]]'
t "initramfs rebuilt on unbind"                        '[[ -e $tmp/initramfs-rebuilt ]]'
rm -f "$tmp/initramfs-rebuilt"
t "unbind with nothing configured is a no-op"          '$G unbind | grep -q "nothing to do" && [[ ! -e $tmp/initramfs-rebuilt ]]'
t "status reports not configured"                      '$G status | grep -q "Boot config for vfio: no"'

rm -rf "$tmp/sys/kernel/iommu_groups/16"
t "bind refuses without IOMMU"                         '! $G bind >/dev/null 2>&1 && [[ ! -e "$S" ]]'
t "bad command exits 2"                                '$G nope >/dev/null 2>&1; [[ $? == 2 ]]'
exit $fail
