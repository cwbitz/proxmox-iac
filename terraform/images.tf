# Terraform-native VM image catalog (the single source of truth for VM base
# images). `vms.<name>.image` is a key of this map.
#
# method = "import"  : uncompressed qcow2/raw served by `download_file`
#                      (content_type "import"); the VM imports it directly via
#                      disk.import_from. No PVE template, no clone.
# method = "iso"     : the file lives on an iso-content storage and is imported
#                      via disk.file_id. Used for archives that must be prepared
#                      on the host (prepare = "xz" | "tar-qcow2" | "vhdx-qcow2"
#                      | "vmdk-qcow2") or for prebuilt images (prepare = "none",
#                      e.g. NixOS or a hand-built Windows golden image).
#
# The `os` value selects the cloud-init user-data family rendered by
# modules/node (debian | rhel | suse | arch | kali | freebsd | nixos | windows),
# or `none` for images that do NOT consume cloud-init at all (TrueNAS, OpenWrt,
# ...): such VMs are created by importing the local image verbatim, with NO
# cloud-init drive and NO user-data injected.
# `windows` renders cloudbase-init user-data (configdrive2) instead of cloud-init
# — see docs/design-windows-golden-image.md.
#
# `file_name` is the image on the datastore: for method "import" the downloaded
# qcow2; for method "iso" the final disk imported by the VM (e.g. after
# preparation). PVE's download-url rejects a `.qcow2` extension for iso content,
# so iso-datastore files use `.img` (disk.file_format = "qcow2").
#
# Mirrors: images come from official sources where fast enough. The Arch and
# FreeBSD images use fast CN mirrors (the official hosts are slow/stall from the
# PVE node); adjust if your network differs.

variable "vm_images" {
  description = "[OPTIONAL] Terraform-native VM image catalog. `vms.<name>.image` selects an entry. Override any entry in terraform.tfvars; add your own."
  type = map(object({
    os           = string
    method       = string
    prepare      = optional(string, "none")
    url          = optional(string)
    file_name    = string
    archive_name = optional(string)
    ostype       = optional(string, "l26")
  }))
  default = {
    "debian-13-generic" = {
      os        = "debian"
      method    = "import"
      url       = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-generic-amd64.qcow2"
      file_name = "debian-13-generic-amd64.qcow2"
    }
    "ubuntu-26.04-genericcloud" = {
      os        = "debian"
      method    = "import"
      url       = "https://cloud-images.ubuntu.com/releases/26.04/release/ubuntu-26.04-server-cloudimg-amd64.img"
      file_name = "ubuntu-26.04-server-cloudimg-amd64.qcow2"
    }
    "rocky-10-genericcloud" = {
      os        = "rhel"
      method    = "import"
      url       = "https://dl.rockylinux.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base.latest.x86_64.qcow2"
      file_name = "rocky-10-genericcloud.qcow2"
    }
    "almalinux-10-genericcloud" = {
      os        = "rhel"
      method    = "import"
      url       = "https://repo.almalinux.org/almalinux/10/cloud/x86_64/images/AlmaLinux-10-GenericCloud-latest.x86_64.qcow2"
      file_name = "almalinux-10-genericcloud.qcow2"
    }
    "fedora-44-generic" = {
      os        = "rhel"
      method    = "import"
      url       = "https://download.fedoraproject.org/pub/fedora/linux/releases/44/Cloud/x86_64/images/Fedora-Cloud-Base-Generic-44-1.7.x86_64.qcow2"
      file_name = "fedora-44-generic.qcow2"
    }
    "centos-10-genericcloud" = {
      os        = "rhel"
      method    = "import"
      url       = "https://cloud.centos.org/centos/10-stream/x86_64/images/CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2"
      file_name = "centos-10-genericcloud.qcow2"
    }
    "opensuse-16.0" = {
      os        = "suse"
      method    = "import"
      url       = "https://download.opensuse.org/distribution/leap/16.0/appliances/Leap-16.0-Minimal-VM.x86_64-Cloud.qcow2"
      file_name = "opensuse-leap-16.0-cloud.qcow2"
    }
    "arch-latest" = {
      os        = "arch"
      method    = "import"
      url       = "https://mirrors.tuna.tsinghua.edu.cn/archlinux/images/latest/Arch-Linux-x86_64-cloudimg.qcow2"
      file_name = "arch-linux-x86_64-cloudimg.qcow2"
    }
    "kali-2026.2-genericcloud" = {
      os           = "kali"
      method       = "iso"
      prepare      = "tar-qcow2"
      url          = "https://kali.download/cloud-images/current/kali-linux-2026.2-cloud-genericcloud-amd64.tar.xz"
      archive_name = "kali-2026.2-cloud-tar.img"
      file_name    = "kali-2026.2-cloud.img"
    }
    "freebsd-15.1-basic-cloudinit-ufs" = {
      os           = "freebsd"
      method       = "iso"
      prepare      = "xz"
      url          = "https://mirrors.huaweicloud.com/freebsd/releases/VM-IMAGES/15.1-RELEASE/amd64/Latest/FreeBSD-15.1-RELEASE-amd64-BASIC-CLOUDINIT-ufs.qcow2.xz"
      archive_name = "freebsd-15.1-cloudinit-tar.img"
      file_name    = "freebsd-15.1-cloudinit.img"
      ostype       = "other"
    }
    # Built by `make ans-nixos-templates` (control-node Nix builder) and placed
    # on the PVE host's iso storage; Terraform imports it via file_id.
    "nixos-generic" = {
      os        = "nixos"
      method    = "iso"
      prepare   = "none"
      file_name = "nixos-generic.qcow2"
    }
    # Windows 11 golden image. There is NO free ready-made cloud image, so it is
    # built out-of-band (Packer or manual + sysprep) and must ship VirtIO drivers,
    # qemu-guest-agent and cloudbase-init. See docs/design-windows-golden-image.md.
    # Default: place the converted qcow2 on the image storage as the file below
    # (prepare "none"). If instead you publish the VHDX/VMDK at a URL, set
    # prepare = "vhdx-qcow2"/"vmdk-qcow2" and archive_name.
    "windows-11" = {
      os        = "windows"
      method    = "iso"
      prepare   = "none"
      file_name = "windows-11-golden.img"
      ostype    = "win11"
    }
    # Prebuilt images imported verbatim, with NO cloud-init (os = "none").
    # Place the converted disk on the image storage (prepare "none"), or publish
    # it at a URL and set prepare = "xz"/"tar-qcow2"/"vhdx-qcow2"/"vmdk-qcow2".
    "truenas-scale" = {
      os        = "none"
      method    = "iso"
      prepare   = "none"
      file_name = "truenas-scale-golden.img"
      ostype    = "l26"
    }
    "openwrt" = {
      os        = "none"
      method    = "iso"
      prepare   = "none"
      file_name = "openwrt-x86-64-generic-ext4-combined-efi.img"
      ostype    = "l26"
    }
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : contains(["import", "iso"], img.method)
    ])
    error_message = "vm_images.<name>.method must be 'import' or 'iso'."
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : contains(["none", "xz", "tar-qcow2", "vhdx-qcow2", "vmdk-qcow2"], img.prepare)
    ])
    error_message = "vm_images.<name>.prepare must be 'none', 'xz', 'tar-qcow2', 'vhdx-qcow2' or 'vmdk-qcow2'."
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : contains(["debian", "rhel", "suse", "arch", "kali", "freebsd", "nixos", "windows", "none"], img.os)
    ])
    error_message = "vm_images.<name>.os must be one of: debian, rhel, suse, arch, kali, freebsd, nixos, windows, none."
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : img.prepare == "none" || try(img.url, "") != ""
    ])
    error_message = "vm_images.<name>: a non-'none' prepare requires a url to download."
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : img.prepare == "none" || try(img.archive_name, "") != ""
    ])
    error_message = "vm_images.<name>: a non-'none' prepare requires archive_name."
  }
}
