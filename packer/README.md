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
`output/Win11_25H2_English_x64_v2.qcow2`.

## Publish to the repo's Terraform flow

**Prebuilt (catalog default)**: copy the produced disk (qcow2, or the VHDX/VMDK
straight from any hypervisor) to the PVE host's image storage as
`Win11_25H2_English_x64_v2.img`
(`/var/lib/vz/template/iso/Win11_25H2_English_x64_v2.img`), then set
`vms.<name>.image = "windows-11"` plus `bios = "ovmf"`, `tpm = true`.

The `.img` extension is required by PVE's directory `iso` content; the actual
content format (qcow2/raw/vhdx/vmdk) is auto-detected by `qm disk import`, so no
`qemu-img convert` is needed.

After either, `terraform apply` imports the disk via `file_id` and PVE injects
the configdrive2 data (users/network) that cloudbase-init consumes on first boot.

## On-PVE unattended build (no Packer; verified)

When you already have the Windows and virtio-win ISOs on the PVE host, the image
can be built entirely on the node with `qm` + an autounattend CD (no Packer):

1. Stage `autounattend-pve.xml` + the VirtIO `w11/amd64` drivers and build the
   autounattend CD:
   ```bash
   genisoimage -o /var/lib/vz/template/iso/autounattend-win11.iso \
     -J -R -V AUTOUNATTEND <staging-dir>   # contains autounattend.xml + drivers/ + provision-golden.ps1
   ```
2. Create the build VM with a **SATA** system disk (no VirtIO storage driver is
   needed during setup; the drivers are installed afterwards by the provisioner)
   plus UEFI/TPM, and attach the Windows ISO (boot), the virtio-win ISO and the
   autounattend ISO:
   ```bash
   qm create 82020 --name win11-build --machine q35 --bios ovmf \
     --efidisk0 local-lvm:0,efitype=4m,pre-enrolled-keys=1 \
     --tpmstate0 local-lvm:0,version=v2.0 --scsihw virtio-scsi-single \
     --sata0 local-lvm:64 \
     --ide0 local:iso/autounattend-win11.iso,media=cdrom \
     --ide2 local:iso/Win11_25H2_English_x64_v2.iso,media=cdrom \
     --ide3 local:iso/virtio-win-0.1.302.iso,media=cdrom \
     --boot order=ide2 --net0 virtio,bridge=vmbr0 --agent enabled=1 \
     --ostype win11 --memory 8192 --cores 4
   qm start 82020
   ```
   UEFI shows Windows' "Press any key to boot from CD or DVD" — send a key once
   (`qm sendkey 82020 ret`). Do **not** spam Enter at the disk-selection screen
   (it can focus Cancel).
3. `provision-golden.ps1` runs at first logon (FirstLogonCommands): installs the
   VirtIO drivers + qemu-guest-agent from the `virtio-win*` CD, installs and
   configures cloudbase-init, then `sysprep /generalize /oobe /shutdown`. The VM
   powers off.
4. Convert the disk into the golden image Terraform imports:
   ```bash
   qemu-img convert -f raw -O qcow2 /dev/pve/vm-82020-disk-0 \
     /var/lib/vz/template/iso/Win11_25H2_English_x64_v2.img
   ```
   (Adjust the LV name to the SATA disk, e.g. `vm-82020-disk-1`.)
5. `qm destroy 82020 --purge 1`, then set `vms.<name>.image = "windows-11"`,
   `bios = "ovmf"`, `tpm = true` and `terraform apply`.

Verified: the resulting image boots on a VirtIO **SCSI** disk (vioscsi installed
by the provisioner), qemu-guest-agent is up, and cloudbase-init applies
timezone/hostname/admin user + password over configdrive2.

