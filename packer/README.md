# Windows golden image (Packer)

Reference Packer build for the Windows 11 image consumed by
`terraform/images.tf` (catalog entry `windows-11`). See
`docs/design-windows-golden-image.md` for the full design.

> Untested in this repo's CI: it needs a licensed Windows ISO and a build host
> with KVM + OVMF + (optionally) `swtpm` for TPM 2.0.

## Prerequisites on the build host

- `packer` (>= 1.9) with the `qemu` plugin (`packer init` downloads it)
- QEMU/KVM, OVMF (`/usr/share/OVMF/OVMF_CODE_4M.fd`)
- `swtpm` if you want a real TPM during the build (or rely on the `LabConfig`
  bypass in `http/autounattend.xml`)
- A Windows 11 ISO with a known SHA256

## Files

| File | Purpose |
|---|---|
| `windows-11.pkr.hcl` | Packer template (QEMU builder, UEFI, WinRM communicator) |
| `http/autounattend.xml` | Answers Windows Setup (disk, drivers, Admin, OOBE, TPM bypass) |
| `scripts/install-virtio-guest-tools.ps1` | Installs VirtIO drivers + qemu-guest-agent from `virtio-win.iso` |
| `scripts/install-cloudbase-init.ps1` | Installs + configures cloudbase-init (ConfigDriveService) |

## Build

```bash
packer init packer
packer build \
  -var 'windows_iso_url=/isos/Win11.iso' \
  -var 'windows_iso_checksum=sha256:...' \
  packer/windows-11.pkr.hcl
```

The builder installs Windows, injects the VirtIO drivers, installs
`virtio-win-guest-tools` + cloudbase-init, then runs
`sysprep /generalize /oobe /shutdown`. The artifact is
`output/windows-11-golden.qcow2`.

## Publish to the repo's Terraform flow

Two options:

1. **Prebuilt (catalog default)**: copy the qcow2 to the PVE host's image
   storage as `windows-11-golden.img`
   (`/var/lib/vz/template/iso/windows-11-golden.img`), then set
   `vms.<name>.image = "windows-11"` plus `bios = "ovmf"`, `tpm = true`.

2. **URL + on-host conversion**: publish the raw VHDX at an HTTP(S) URL and
   override the catalog entry with
   `prepare = "vhdx-qcow2"`, `archive_name = "windows-11-golden.vhdx.img"`,
   `url = "..."`; the node module converts it on the PVE host.

After either, `terraform apply` imports the disk via `file_id` and PVE injects
the configdrive2 data (users/network) that cloudbase-init consumes on first boot.
