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
        ▼  place as local:iso/Win11_25H2_English_x64_v2.img  (or publish at a URL)
Terraform
   vm_images["windows-11"]  (os=windows, method=iso, prepare=none)
   → disk.file_id = local:iso/Win11_25H2_English_x64_v2.img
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
   qemu-img convert -f vhdx -O qcow2 windows-11.vhdx Win11_25H2_English_x64_v2.img
   # then copy to the PVE host's iso storage, e.g.
   #   /var/lib/vz/template/iso/Win11_25H2_English_x64_v2.img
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
`<image_storage_id>:iso/Win11_25H2_English_x64_v2.img`. The exact commands and the
working assets live in `packer/README.md`, `packer/http/autounattend-pve.xml`
and `packer/scripts/provision-golden.ps1`.

Verified: the imported image boots on a VirtIO **SCSI** disk (vioscsi is
installed by the provisioner; no SATA is required at deploy), qemu-guest-agent
reports up, and cloudbase-init applies hostname/timezone/admin user + password
and configures the WinRM HTTPS listener from the PVE configdrive2 metadata.

### 3.4 Build in Hyper-V (Windows/Server host) → VHDX → Terraform

If you already run Hyper-V (Windows 11 Pro/Enterprise or Windows Server), you can
install + customize the guest there and hand the disk to Terraform. This is a
valid alternative to the on-PVE build. **No format conversion is needed**: PVE's
import auto-detects the source format, and a directory-storage `iso` volume just
has to use the `.img` extension (PVE only accepts `.iso`/`.img` there). Workflow:

1. Hyper-V Manager → **New → Virtual Machine**: **Generation 2** (UEFI), attach
   the Windows ISO, create a dynamic **VHDX** (e.g. 64 GB), enable **TPM** (for
   Windows 11). Windows Server needs no TPM.
2. Install Windows. Install the PVE runtime pieces so the disk is portable:
   - **VirtIO drivers** from `virtio-win.iso` (`viostor`/`vioscsi`, `NetKVM`,
     `vioserial`, `Balloon`) — or plan to deploy with SATA/e1000 instead.
   - **qemu-guest-agent** (`virtio-win-guest-tools.exe`).
   - **cloudbase-init** configured as in §4.
3. Generalize so clones get fresh SIDs:
   `C:\Windows\System32\Sysprep\sysprep.exe /generalize /oobe /shutdown`.
4. With the VM shut down, copy the VHDX (`Export-VM` or plain file copy). Use
   `Convert-VHD -VHDType Dynamic` if you need a smaller/sparse file.
5. Copy the VHDX to the PVE host's iso storage under the `.img` name the catalog
   expects (the content stays VHDX; only the extension must be `.img`):

   ```bash
   # e.g. /var/lib/vz/template/iso/ = the `local` storage's iso dir
   cp Win11_25H2_English_x64_v2.vhdx /var/lib/vz/template/iso/Win11_25H2_English_x64_v2.img
   ```

   The default catalog entry already points at that file
   (`windows-11`: `prepare = "none"`, `file_name = "Win11_25H2_English_x64_v2.img"`),
   so `vms.<name>.image = "windows-11"` is enough. `qm disk import` (invoked by
   `disk.file_id`) runs `qemu-img` with auto-detect and reads the VHDX directly.
   If you prefer a QCOW2 file on disk, convert it yourself first
   (`qemu-img convert -f vhdx -O qcow2 in.vhdx out.img`); it is not required.

Caveats: a Gen2 Hyper-V disk is UEFI and boots under PVE OVMF (the ESP carries
`\EFI\Boot\bootx64.efi`); keep Secure Boot **off** unless the image is
Secure-Boot-signed; the disk must carry the VirtIO drivers (or deploy with
SATA + e1000) or Windows will not find its boot disk on PVE.

### 3.5 Build hosts: Linux (KVM), Windows, WSL

- **Packer `qemu` builder** (the `packer/` reference) needs hardware
  virtualization (`/dev/kvm`). On a **Linux** host that is the normal case. On
  **WSL2** it works only if nested virtualization is enabled and `/dev/kvm`
  exists (Windows 11 + recent WSL2 do support nested virt; verify with
  `ls /dev/kvm`). Without `/dev/kvm`, QEMU falls back to software emulation (TCG)
  which is impractically slow for a Windows install.
- **Packer `hyperv-iso` builder** requires a **native Windows host** with
  Hyper-V enabled (not WSL); it then produces a VHDX directly, which you feed to
  Terraform as in §3.4.
- **On-PVE `qm` build** (§3.3) needs no external build host at all and is the
  method verified in this repo.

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
  (`os = "windows"`, `method = "iso"`, `prepare = "none"`, `ostype = "win11"`).
  The operator places the installed disk as `Win11_25H2_English_x64_v2.img` on
  the image storage; the file content may be vhdx/vmdk/qcow2/raw — PVE's
  `qm disk import` auto-detects it (the `.img` extension is required only because
  directory storages accept `.iso`/`.img` for `iso` content).
- **Local-image gate**: because `prepare = "none"` downloads nothing,
  `terraform_data.image_precheck` SSHes to the node and asserts the file exists
  at `<image_storage_id>:iso/<file_name>`, failing with an actionable message.
  Without this gate the failure would only surface as a cryptic `qm importdisk`
  error mid-apply.
- **No cloud-init** (`os = "none"`): TrueNAS/OpenWrt-style images are imported
  verbatim with no cloud-init drive and no user-data; configure the guest
  internally.
- **Archive preparation** (`modules/node/main.tf`, `image_prepare`): only
  ARCHIVES are preprocessed (`prepare = "xz"` decompresses a `.qcow2.xz`;
  `prepare = "tar-qcow2"` extracts `disk.raw` from a `.tar.xz` and converts it).
  A prebuilt VHDX/VMDK/QCOW2/raw disk needs NO preparation or conversion.
- **Firmware / TPM** (`modules/node/main.tf`): per-VM `bios = "ovmf"` creates an
  EFI vars disk; Secure Boot (`pre_enrolled_keys`) is driven by the opt-in
  per-VM `secure_boot` knob, which is OFF by default (Windows 11 installs and
  boots without it; unsigned UEFI bootloaders such as TrueNAS/openwrt are
  rejected when it is on); the new per-VM `tpm = true` emits a `tpm_state` block
  (version `v2.0`). Windows 11 needs TPM 2.0; Secure Boot only for verified
  boot / BitLocker attestation.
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
- Decide where the golden artifact lives (local PVE iso storage as
  `<name>.img` vs an internal HTTP artifact downloaded out-of-band; Terraform's
  `file_id` import auto-detects vhdx/vmdk/qcow2/raw content, no conversion).
- If automation is wanted, wire `packer build` into a scheduled pipeline that
  publishes a new image + SHA256 and updates the catalog URL.
- `virtio-win` / cloudbase-init versions should be pinned and refreshed by
  Renovate once the Packer build is validated.
