# Runbook: full teardown

Leaves the host as if the project had never been deployed: no VM, no libvirt objects, no
host DNS or CA changes, no local state or secrets. The next `mise run up` starts from zero
(new CA, new OpenBao keys, new age key).

Run every command from the repository root.

## 1. Destroy the infrastructure

```bash
mise run down
```

Deletes the VM, its volumes, the storage pool and the libvirt network. OpenTofu asks for
confirmation. All cluster data (OpenBao, Gitea, Harbor, databases, MLflow) is lost.

## 2. Check that libvirt is empty

```bash
virsh -c qemu:///system list --all | grep ai-dev
virsh -c qemu:///system net-list --all | grep ai-dev
virsh -c qemu:///system pool-list --all | grep ai-dev
ls /var/lib/libvirt/images/ai-dev
```

Expected: no output from the `grep` commands, and `ls` reports that the directory does not
exist. If an object is left (for example after a failed destroy), remove it by hand:

```bash
virsh -c qemu:///system destroy <vm> ; virsh -c qemu:///system undefine <vm> --nvram
virsh -c qemu:///system net-destroy ai-dev ; virsh -c qemu:///system net-undefine ai-dev
virsh -c qemu:///system pool-destroy ai-dev ; virsh -c qemu:///system pool-undefine ai-dev
sudo rm -rf /var/lib/libvirt/images/ai-dev
```

## 3. Remove the local CA from the host trust store

```bash
mise run ca:untrust
mise run ca:status
```

Deletes `/usr/local/share/ca-certificates/ai-dev-local-ca.crt` and refreshes the store
(sudo). If you imported `.secrets/ca.crt` by hand into Firefox or Chrome (NSS), delete it
there too: those browsers keep their own store.

## 4. Check the host DNS

The split DNS for `*.ai.local.test` lives on the libvirt bridge link, so it disappears with
the network in step 1. Check it:

```bash
resolvectl status | grep -n 'ai.local.test'
```

Expected: no output. `mise run dns:remove` is not needed (and fails, because the network no
longer exists).

## 5. Delete the local OpenTofu state

```bash
rm -f iac/terraform.tfstate iac/terraform.tfstate.backup
```

The state only describes resources that no longer exist. Do this only after step 2 is
clean: without state, OpenTofu cannot destroy leftovers for you.

## 6. Delete the SOPS material and the project secrets

> Irreversible. Without the age key no `*.sops` file can be decrypted again. Back up
> `.secrets/` first if you might need it.

All SOPS material of the project lives in `.secrets/` (`SOPS_AGE_KEY_FILE` in `mise.toml`
points there):

| File | Content |
| --- | --- |
| `age.key` | project age identity (private key) |
| `.sops.yaml` | SOPS rules that encrypt to that identity |
| `ca.key.sops` | local CA private key |
| `openbao-unseal.key.sops`, `openbao-admin-password.sops` | OpenBao unseal key and admin password |
| `tofu-state-passphrase.sops` | passphrase of the tofu-controller states |

`.secrets/` also holds `ca.crt`, `kubeconfig` and `talosconfig`. Delete the SOPS files
first, then the directory:

```bash
rm -f .secrets/*.sops .secrets/.sops.yaml .secrets/age.key
rm -rf .secrets
ls -a .secrets
```

Expected: `ls` reports that the directory does not exist.

The project never writes to the global SOPS key file (`~/.config/sops/age/keys.txt`). Do not
delete that file: it holds your personal keys. The decrypted values that OpenTofu loaded
into the cluster (OpenBao) were deleted with the VM in step 1.

`mise run up` runs `secrets:init`, which creates a new age key, new SOPS rules and new
encrypted secrets.

## 7. Optional: delete local caches

```bash
rm -rf iac/.terraform iac/.helm
```

Provider plugins and Helm repository cache. `up` downloads them again (slower first run).
Keep `iac/.terraform.lock.hcl`: it is committed.

## 8. Optional: give the GPU back to the host

Only if you ran `mise run gpu:bind`:

```bash
mise run gpu:unbind
sudo reboot
mise run gpu:status
```

## 9. Final check

```bash
git status --short --ignored iac .secrets
mise run ca:status
virsh -c qemu:///system list --all
```

Expected: no `.secrets/` or `terraform.tfstate*`, CA not trusted, no `ai-dev` VM.
