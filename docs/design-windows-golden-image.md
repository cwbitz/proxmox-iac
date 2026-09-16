# Design: Windows guests via cloudbase-init (golden image)

Status: **golden image built and verified end-to-end** (on-PVE unattended
`qm` + autounattend flow). The Packer template remains a reference.
Scope: how Windows VMs fit (and do not fit) the Terraform image-import model of
this repo, and what is already wired versus what still requires a hand-built
image.

Related: `terraform/images.tf` (`windows-11` catalog entry),
`terraform/modules/node/user_data/windows.yaml.tftpl`,
`terraform/modules/node/main.tf` (`os = "windows"`, `tpm_state`, archive
preparation), `packer/`, and the Windows note in `docs/runbooks.md`.

## 1. Why Windows is different

The Linux families are created by importing an official cloud image and letting
**cloud-init** do the first-boot customization. Windows breaks every part of
that assumption:

| Aspect | Linux families | Windows |
|---|---|---|
| First-boot agent | `cloud-init` (in the image) | **cloudbase-init** (must be installed into the image) |
| Datasource | NoCloud / ConfigDrive (PVE `citype=nocloud`) | **ConfigDrive v2** (PVE `citype=configdrive2`, the default for `ostype=win*`) |
| Ready cloud image | official, free, downloadable | **none free**; must be built by hand |
| Offline customization | possible (was virt-customize) | not for installing the agent; requires booting Windows |
| Passwords | hashed (`$6$…`) | cloudbase-init expects **plaintext** |
| Firmware | SeaBIOS (default) | UEFI (OVMF) + TPM 2.0 for Windows 11 |

Consequence: our `image_prepare` step (downloading/deriving a disk on the PVE
host) can only **convert disk formats** (VHDX/VMDK → qcow2) for Windows. It
cannot install drivers, the guest agent or cloudbase-init — that is done when
**building the golden image**.

## 2. Target architecture

```
Packer / manual (control node or a build VM)
   Windows ISO + virtio-win.iso + autounattend.xml
   → install Windows (VirtIO drivers during setup)
   → install virtio-win-guest-tools (drivers + qemu-guest-agent)
   → install + configure cloudbase-init (ConfigDriveService)
   → sysprep /generalize /oobe /shutdown
   → qemu-img convert VHDX/VMDK → qcow2
        │
        ▼  place as local:iso/windows-11-golden.img  (or publish at a URL)
Terraform
   vm_images["windows-11"]  (os=windows, method=iso, prepare=none|vhdx-qcow2)
   → disk.file_id = local:iso/windows-11-golden.img
   → OSType win11 + bios=ovmf + efi_disk + tpm=true
   → configdrive2: user_account / network (PVE) + cloudbase-init user-data
        │
        ▼
PVE creates the VM; cloudbase-init on first boot applies hostname / user /
password / network / NTP (may reboot once).
```

## 3. Golden image: build steps

### 3.1 Manual (reference)

1. Create a build VM: **q35 + OVMF (UEFI) + TPM 2.0**, a **virtio** disk, a CD
   with the Windows ISO and a second CD with `virtio-win.iso`. Attach a
   **virtio-serial** device (for the guest agent) and the network as virtio.
2. Install Windows. At the disk step choose **Load driver** and browse the
   virtio-win CD (`viostor`/`vioscsi`, `NetKVM`, `vioserial`, `vioinput` for the
   `amd64\<os>` sub-directory).
3. After the first logon, install the drivers and agents: run
   `virtio-win-guest-tools.exe` from the virtio-win CD (installs the VirtIO
   drivers, **qemu-guest-agent** and the SPICE agent). This is what makes
   `agent_enabled = true` work.
4. Install **cloudbase-init** and configure
   `C:\Program Files\Cloudbase Solutions\Cloudbase-Init\conf\cloudbase-init.conf`
   (see §4).
5. Generalize and shut down:

   ```powershell
   C:\Windows\System32\Sysprep\sysprep.exe /generalize /oobe /shutdown /unattend:Unattend.xml
   ```

   (`/unattend` is a Windows answer file generated with the Windows ADK / SIM;
   cloudbase-init itself ships `cloudbase-init-unattend.conf`, which is the
   config it uses *during* the sysprep pass, not the Unattend.xml.)
6. Convert the disk and publish it:

   ```bash
   qemu-img convert -f vhdx -O qcow2 windows-11.vhdx windows-11-golden.img
   # then copy to the PVE host's iso storage, e.g.
   #   /var/lib/vz/template/iso/windows-11-golden.img
   ```

### 3.2 Automated (Packer)

`packer/` contains an HCL2 template (`packer/windows-11.pkr.hcl`) plus
`autounattend.xml` and PowerShell provisioners that run the steps above
unattended: install drivers, install `qemu-guest-agent` + cloudbase-init,
generalize with `sysprep`, shut down, and emit a qcow2. See `packer/README.md`
for the variables (Windows ISO URL, virtio-win ISO URL, output directory) and
how to run it. This is a **reference** template (untested in this repo's CI
because it needs a licensed Windows ISO and KVM/swtpm).

### 3.3 On-PVE unattended build (verified)

The image was produced entirely on the PVE node with `qm` + an autounattend CD
(no Packer): a SATA system disk (so Setup needs no VirtIO storage driver), UEFI
+ TPM, the Windows and virtio-win ISOs and an autounattend CD that carries the
`w11/amd64` drivers, `autounattend-pve.xml` and `provision-golden.ps1`. On first
logon the provisioner installs the VirtIO drivers + qemu-guest-agent, installs
and configures cloudbase-init, then `sysprep /generalize /oobe /shutdown`. The
disk is converted with `qemu-img convert -O qcow2` to
`<image_storage_id>:iso/windows-11-golden.img`. The exact commands and the
working assets live in `packer/README.md`, `packer/http/autounattend-pve.xml`
and `packer/scripts/provision-golden.ps1`.

Verified: the imported image boots on a VirtIO **SCSI** disk (vioscsi is
installed by the provisioner; no SATA is required at deploy), qemu-guest-agent
reports up, and cloudbase-init applies hostname/timezone/admin user + password
and configures the WinRM HTTPS listener from the PVE configdrive2 metadata.

## 4. cloudbase-init configuration (baked into the image)

`cloudbase-init.conf` (default pass):

```ini
[DEFAULT]
username=Admin
groups=Administrators
inject_user_password=true
first_logon_behaviour=no
rename_admin_user=true
allow_reboot=false
metadata_services=cloudbaseinit.metadata.services.configdrive.ConfigDriveService
plugins=cloudbaseinit.plugins.common.mtu.MTUPlugin,
        cloudbaseinit.plugins.common.sethostname.SetHostNamePlugin,
        cloudbaseinit.plugins.windows.createuser.CreateUserPlugin,
        cloudbaseinit.plugins.common.networkconfig.NetworkConfigPlugin,
        cloudbaseinit.plugins.common.sshpublickeys.SetUserSSHPublicKeysPlugin,
        cloudbaseinit.plugins.windows.extendvolumes.ExtendVolumesPlugin,
        cloudbaseinit.plugins.common.userdata.UserDataPlugin,
        cloudbaseinit.plugins.common.setuserpassword.SetUserPasswordPlugin,
        cloudbaseinit.plugins.windows.winrmlistener.ConfigWinRMListenerPlugin,
        cloudbaseinit.plugins.common.localscripts.LocalScriptsPlugin
```

`cloudbase-init-unattend.conf` is the minimal variant used during the sysprep
pass (MTU + hostname only by default).

Notes:
- `ConfigDriveService` must be listed first so PVE's configdrive2 is found
  without waiting for a network metadata service.
- `ExtendVolumesPlugin` grows the system partition to the disk size Terraform
  set — the Windows analogue of Linux `growpart`.
- `ConfigWinRMListenerPlugin` enables WinRM over HTTPS for post-boot remote
  management (Ansible/`winrm`).
- `SetUserPasswordPlugin` + `inject_user_password=true` consume the admin
  password that PVE places in the config drive.

## 5. Terraform wiring (implemented scaffolding)

- **Image catalog** (`terraform/images.tf`): `windows-11`
  (`os = "windows"`, `method = "iso"`, `ostype = "win11"`). `prepare = "none"`
  assumes the operator places `windows-11-golden.img` on the image storage; if
  the golden image is published as a VHDX/VMDK at a URL, override the catalog
  entry with `prepare = "vhdx-qcow2"` / `"vmdk-qcow2"` + `archive_name` + `url`
  and the node module converts it on the host.
- **Local-image gate**: because `prepare = "none"` downloads nothing,
  `terraform_data.image_precheck` SSHes to the node and asserts the file exists
  at `<image_storage_id>:iso/<file_name>`, failing with an actionable message
  (how to place it / how to switch to a URL). Without this gate the failure would
  only surface as a cryptic `qm importdisk` error mid-apply.
- **No cloud-init** (`os = "none"`): TrueNAS/OpenWrt-style images are imported
  verbatim with no cloud-init drive and no user-data; configure the guest
  internally.
- **Archive preparation** (`modules/node/main.tf`, `image_prepare`): new
  `prepare` values `vhdx-qcow2` and `vmdk-qcow2` run
  `qemu-img convert -f vhdx|vmdk -O qcow2` on the PVE host. This is the ONLY
  Windows-specific preprocessing; drivers/agents are baked in the image.
- **Firmware / TPM** (`modules/node/main.tf`): per-VM `bios = "ovmf"` creates an
  EFI vars disk (`pre_enrolled_keys = true`, needed for Secure Boot); the new
  per-VM `tpm = true` emits a `tpm_state` block (version `v2.0`). Windows 11
  needs both.
- **User-data** (`modules/node/user_data/windows.yaml.tftpl`): a cloudbase-init
  `#cloud-config` fragment (`set_hostname`, `set_timezone`, `ntp`, `users`).
  Note it carries the admin password in **plaintext** because cloudbase-init has
  no crypt-hash key on Windows.

Example VM (also in `terraform/examples/vms-by-os.tfvars.example`):

```hcl
win-01 = {
  vm_id        = 1200
  node_name    = "pve-node-1"
  image        = "windows-11"
  cores        = 4
  memory_mb    = 8192
  disk_size_gb = 64
  bios         = "ovmf"
  tpm          = true
  tags         = ["windows"]
}
```

> `ostype=win11` makes PVE use `citype=configdrive2`, which is what
> cloudbase-init's `ConfigDriveService` expects.

## 6. Security notes

- **Windows passwords are plaintext by design here.** cloudbase-init's
  `users[].passwd` (and PVE's `cipassword` for Windows) are clear text; there is
  no hashed alternative. The secret therefore appears in the snippet and in the
  Terraform state — protect the state with encryption (see
  `docs/design-secrets-state.md`) and treat the PVE node as a trust boundary.
- Build the golden image from a **patched, minimal** Windows install, and keep
  the artifact under version control/hash verification.
- Do not activate Windows in the image; use KMS/AVMA at deploy time
  (`WindowsLicensingPlugin`).

## 7. Verification checklist (once an image exists)

1. `terraform apply` creates the VM with `file_id` from the golden image; the
   disk imports without error.
2. Guest boots under OVMF; TPM present; `qm agent <id> ping` succeeds
   (qemu-guest-agent installed).
3. cloudbase-init log (`log\cloudbase-init.log`) shows ConfigDriveService
   loaded and plugins ran; hostname matches the VM name.
4. The admin user exists, the injected password works, and the system partition
   was extended to `disk_size_gb`.
5. Network (static or DHCP) matches `ip_cidr`/`gateway`; NTP/timezone applied.
6. `Get-Service cloudbase-init` is running; a second boot is idempotent.

## 8. Open items / decisions

- Pick a Windows edition/licensing model (Windows 11 Pro/Enterprise vs Server).
- Decide where the golden artifact lives (local PVE iso storage vs an internal
  HTTP artifact served through `prepare = "vhdx-qcow2"`).
- If automation is wanted, wire `packer build` into a scheduled pipeline that
  publishes a new image + SHA256 and updates the catalog URL.
- `virtio-win` / cloudbase-init versions should be pinned and refreshed by
  Renovate once the Packer build is validated.
