# Packer template: build a Windows 11 golden image for this repo's Terraform
# image-import flow. See docs/design-windows-golden-image.md.
#
# This is a REFERENCE template: it needs a licensed Windows ISO and a host with
# KVM + OVMF + swtpm. It is not exercised by CI.
#
#   packer init packer
#   packer build \
#     -var 'windows_iso_url=/path/win11.iso' \
#     -var 'windows_iso_checksum=sha256:...' \
#     packer/windows-11.pkr.hcl
#
# Result: output/Win11_25H2_English_x64_v2.qcow2, to be placed on the PVE host's iso
# storage as `Win11_25H2_English_x64_v2.img` (catalog entry `windows-11`), or published
# at a URL and consumed via `prepare = "vhdx-qcow2"`.

packer {
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = "~> 1.1"
    }
  }
}

variable "windows_iso_url" {
  type        = string
  description = "Path or URL to the Windows 11 installation ISO."
}

variable "windows_iso_checksum" {
  type        = string
  description = "Checksum of the Windows ISO, e.g. sha256:...."
}

variable "virtio_win_iso_url" {
  type        = string
  default     = "https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso"
  description = "virtio-win.iso (drivers + qemu-guest-agent)."
}

variable "output_dir" {
  type    = string
  default = "output"
}

variable "admin_password" {
  type      = string
  default   = "REPLACE_ME_build_pw"
  sensitive = true
}

source "qemu" "windows-11" {
  iso_urls         = [var.windows_iso_url, var.virtio_win_iso_url]
  iso_checksum     = var.windows_iso_checksum
  output_directory = var.output_dir
  vm_name          = "Win11_25H2_English_x64_v2.qcow2"
  format           = "qcow2"

  accelerator = "kvm"
  cpus        = 4
  memory      = 8192
  disk_size   = "65536"

  # virtio disk/NIC and the serial channel used by qemu-guest-agent.
  net_device        = "virtio-net"
  disk_interface    = "virtio"
  serial            = "pty"

  # UEFI + TPM 2.0 (Windows 11). Secure Boot can stay disabled during the build
  # thanks to the LabConfig bypass in autounattend.xml; the target VM provides
  # OVMF + TPM via Terraform (bios = "ovmf", tpm = true).
  efi_boot          = true
  efi_firmware_code = "/usr/share/OVMF/OVMF_CODE_4M.fd"
  efi_firmware_vars = "/usr/share/OVMF/OVMF_VARS_4M.fd"
  # swtpm-backed TPM (requires swtpm installed on the build host):
  # qemuargs = [
  #   ["-chardev", "socket,id=chrtpm,path=/tmp/swtpm-sock"],
  #   ["-tpmdev", "emulator,id=tpm0,chardev=chrtpm"],
  #   ["-device", "tpm-tis,tpmdev=tpm0"],
  # ]

  http_directory = "http"
  # autounattend on a floppy is the most portable way to auto-answer setup.
  floppy_files = ["http/autounattend.xml"]

  # Press a key at "Press any key to boot from CD or DVD".
  boot_wait    = "5s"
  boot_command = ["<wait><spacebar><wait><spacebar>"]

  communicator   = "winrm"
  winrm_username = "Admin"
  winrm_password = var.admin_password
  winrm_timeout  = "45m"
  # Build VM only: plain HTTP WinRM on an isolated network. The golden image is
  # configured with an HTTPS listener by cloudbase-init at deploy time.
  winrm_use_ssl = false

  shutdown_command = "shutdown /s /t 5 /f"
  shutdown_timeout = "15m"
}

build {
  sources = ["source.qemu.windows-11"]

  # Install VirtIO drivers + qemu-guest-agent, then cloudbase-init.
  provisioner "powershell" {
    scripts = [
      "scripts/install-virtio-guest-tools.ps1",
      "scripts/install-cloudbase-init.ps1",
    ]
  }

  # Generalize the image so it can be cloned. cloudbase-init runs the normal
  # pass on the next boot (driven by PVE's configdrive2).
  provisioner "powershell" {
    inline = [
      "& $env:SystemRoot\\System32\\Sysprep\\sysprep.exe /generalize /oobe /shutdown /quiet /unattend:$env:SystemRoot\\System32\\Sysprep\\unattend.xml",
      "Stop-Computer -Force",
    ]
    elevated_user     = "Admin"
    elevated_password = var.admin_password
  }
}
