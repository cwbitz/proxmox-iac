# Terraform-native VM image catalog (the single source of truth for VM base
# images). `vms.<name>.image` is a key of this map.
#
# method = "import"  : uncompressed qcow2/raw served by `download_file`
#                      (content_type "import"); the VM imports it directly via
#                      disk.import_from. No PVE template, no clone.
# method = "iso"     : the file lives on an iso-content storage and is imported
#                      via disk.file_id. Used for archives that must be unpacked
#                      on the host (prepare = "xz" | "tar-qcow2") or for prebuilt
#                      installed disks (prepare = "none", e.g. NixOS, TrueNAS or
#                      a hand-built Windows disk).
#
# The `os` value selects the cloud-init user-data family rendered by
# modules/node (debian | rhel | suse | arch | kali | freebsd | nixos | windows),
# or `none` for images that do NOT consume cloud-init at all (TrueNAS, OpenWrt,
# ...): such VMs are created by importing the local image verbatim, with NO
# cloud-init drive and NO user-data injected.
# `windows` renders cloudbase-init user-data (configdrive2) instead of cloud-init.
#
# `file_name` is the final image on the datastore imported by the VM:
#   * method "import": the downloaded qcow2 (on `import` content).
#   * method "iso"   : `<name>.img` on `iso` content. PVE directory storages only
#     accept `.iso`/`.img` for iso content, but the FILE CONTENT may be any
#     format QEMU understands (qcow2 / raw / vhdx / vmdk): `disk.file_id`
#     resolves the path and PVE's `qm disk import` auto-detects the real format.
#     So a VHDX/VMDK/raw disk just has to be named `.img` — no conversion.
#
# Mirrors: images come from official sources where fast enough. The Arch and
# FreeBSD images use fast CN mirrors (the official hosts are slow/stall from the
# PVE node); adjust if your network differs.
#
# IMMUTABLE URLS (IMPORTANT): pin a DATED/versioned image URL — Ubuntu
# `.../releases/<ver>/release-<YYYYMMDD>/...`, Debian `.../<suite>/<YYYYMMDD>-<build>/...`,
# Rocky `.../Rocky-<ver>-GenericCloud-<rel>-<date>.x86_64.qcow2` — so the checksum
# pin stays STABLE and the catalog never needs editing on a rolling release.
# Do NOT pair a rolling `latest`/`release` URL with a `checksum`: the upstream
# image changes in place and the pin drifts (image_verify then fails). If you
# really want a rolling URL, omit `checksum` (no integrity pin) instead.

variable "vm_images" {
  description = "[OPTIONAL] Terraform-native VM image catalog. `vms.<name>.image` selects an entry. Override any entry in terraform/envs/<unit>/terraform.tfvars; add your own."
  type = map(object({
    os      = string
    method  = string
    prepare = optional(string, "none")
    url     = optional(string)
    # Path under the global `vm_image_mirror_root`; used when `url` is omitted.
    mirror_path  = optional(string)
    file_name    = string
    archive_name = optional(string)
    ostype       = optional(string, "l26")
    # Optional integrity pin for the downloaded file (`url`). When set, the
    # provider verifies the existing/downloaded file against it, so an already
    # present image is validated instead of blindly re-downloaded. NOTE: with a
    # checksum set, a rolling `...latest...` URL is content-pinned — refresh the
    # checksum deliberately when you want to pick up an upstream update.
    checksum           = optional(string)
    checksum_algorithm = optional(string, "sha256")
  }))
  default = {
    "debian-13-generic" = {
      os                 = "debian"
      method             = "import"
      url                = "https://cloud.debian.org/images/cloud/trixie/20261001-2618/debian-13-generic-amd64-20261001-2618.qcow2"
      file_name          = "debian-13-generic-amd64.qcow2"
      checksum           = "6f0f93335bdef4ccf523c4317cc663ea52ca23b862667785f3d6d186ab4674a937385ccff0c55996b4b2e4c19e440cdf211e2a75ffa2f6548037ab43950c841d"
      checksum_algorithm = "sha512"
    }
    "ubuntu-26.04-genericcloud" = {
      os        = "debian"
      method    = "import"
      url       = "https://cloud-images.ubuntu.com/releases/26.04/release-20260927/ubuntu-26.04-server-cloudimg-amd64.img"
      file_name = "ubuntu-26.04-server-cloudimg-amd64.qcow2"
      checksum  = "8800651811af9a85465ad1d552add729947bb16488dddb4a9b5305a3d97332b2"
    }
    # Ubuntu 24.04 (noble): ships OpenZFS 2.2 (libzfs5). Used to evaluate
    # community-packaged cockpit-zfs on a newer distro (45Drives' jammy repo).
    "ubuntu-24.04-genericcloud" = {
      os        = "debian"
      method    = "import"
      url       = "https://cloud-images.ubuntu.com/releases/24.04/release-20260926/ubuntu-24.04-server-cloudimg-amd64.img"
      file_name = "ubuntu-24.04-server-cloudimg-amd64.qcow2"
      checksum  = "6a81c37564db9b1ee84e141922625e1d7c5b389b99bb3c572e0243607d5bb4d2"
    }
    "rocky-10-genericcloud" = {
      os        = "rhel"
      method    = "import"
      url       = "https://dl.rockylinux.org/pub/rocky/10/images/x86_64/Rocky-10-GenericCloud-Base.latest.x86_64.qcow2"
      file_name = "rocky-10-genericcloud.qcow2"
      checksum  = "9fc9e9ff16888bb68ac39b0392e25c9c92684d50c85f1cce6ab549363bbc4b48"
    }
    # Rocky 9: used to run ZFS 2.2 + 45Drives cockpit-zfs (libzfs5). The 45Drives
    # el9 repo provides zfs-2.2.x + cockpit-zfs; matches pools at the 2.2 feature
    # level (e.g. com.klarasystems:vdev_zaps_v2).
    "rocky-9-genericcloud" = {
      os        = "rhel"
      method    = "import"
      url       = "https://dl.rockylinux.org/pub/rocky/9/images/x86_64/Rocky-9-GenericCloud-Base.latest.x86_64.qcow2"
      file_name = "rocky-9-genericcloud.qcow2"
      checksum  = "92c206cc6f790c61583247eefe87890f8828420662c17cacf247cec78ab4eec8"
    }
    "fedora-44-generic" = {
      os        = "rhel"
      method    = "import"
      url       = "https://download.fedoraproject.org/pub/fedora/linux/releases/44/Cloud/x86_64/images/Fedora-Cloud-Base-Generic-44-1.7.x86_64.qcow2"
      file_name = "fedora-44-generic.qcow2"
      checksum  = "28680fe5b371a5a82ebf43a31926e086a168e59949d03969c5093e7071f90b7f"
    }
    "centos-10-genericcloud" = {
      os        = "rhel"
      method    = "import"
      url       = "https://cloud.centos.org/centos/10-stream/x86_64/images/CentOS-Stream-GenericCloud-10-latest.x86_64.qcow2"
      file_name = "centos-10-genericcloud.qcow2"
      checksum  = "a09f32a8002d4f89cdd5491c96cc1a9d58099c97750fec52219c3658d5fca211"
    }
    "opensuse-16.0" = {
      os        = "suse"
      method    = "import"
      url       = "https://download.opensuse.org/distribution/leap/16.0/appliances/Leap-16.0-Minimal-VM.x86_64-Cloud.qcow2"
      file_name = "opensuse-leap-16.0-cloud.qcow2"
      checksum  = "c5cd6904632c86d5368dea3896da8c17571c238ef96a0e2c8b0ca1835d796e07"
    }
    "arch-latest" = {
      os        = "arch"
      method    = "import"
      url       = "https://mirrors.tuna.tsinghua.edu.cn/archlinux/images/latest/Arch-Linux-x86_64-cloudimg.qcow2"
      file_name = "arch-linux-x86_64-cloudimg.qcow2"
      checksum  = "d7cc7c86a21b32d6678c001464714f71f4ef7e0d7bbbfca65e99123ac5afc25b"
    }
    "kali-2026.2-genericcloud" = {
      os           = "kali"
      method       = "iso"
      prepare      = "tar-qcow2"
      url          = "https://kali.download/cloud-images/current/kali-linux-2026.2-cloud-genericcloud-amd64.tar.xz"
      archive_name = "kali-2026.2-cloud-tar.img"
      file_name    = "kali-2026.2-cloud.img"
      checksum     = "3f4ca86ae1eca0dc2bf2092f065a959508e186c6b44f85758813a8e9a0604f3e"
    }
    "freebsd-15.1-basic-cloudinit-ufs" = {
      os           = "freebsd"
      method       = "iso"
      prepare      = "xz"
      url          = "https://mirrors.huaweicloud.com/freebsd/releases/VM-IMAGES/15.1-RELEASE/amd64/Latest/FreeBSD-15.1-RELEASE-amd64-BASIC-CLOUDINIT-ufs.qcow2.xz"
      archive_name = "freebsd-15.1-cloudinit-tar.img"
      file_name    = "freebsd-15.1-cloudinit.img"
      ostype       = "other"
      checksum     = "e4ca4db889f8559c9b9dfcacc70405c038476f4b6d41649b152d3809a2ed9e1f"
    }
    # Built by `make nixos-images` (control-node Nix builder) and placed
    # on the PVE host's iso storage; Terraform imports it via file_id.
    "nixos-generic" = {
      os      = "nixos"
      method  = "iso"
      prepare = "none"
      # `.img` (not `.qcow2`): PVE directory `iso` storage rejects `.qcow2` in a
      # `file_id` ("unable to parse directory volume name"); the content format
      # is auto-detected at import.
      file_name = "nixos-generic.img"
    }
    # Windows 11 installed disk. There is NO free ready-made cloud image, so it
    # is built out-of-band by hand (Windows install + sysprep, e.g. on Hyper-V)
    # and must ship VirtIO drivers, qemu-guest-agent and cloudbase-init. Convert
    # it to `.img` and upload it to the image storage. The file is named after
    # the SOURCE Windows ISO (stem + .img); place it as below (prepare "none");
    # the content may be qcow2/raw/vhdx/vmdk (auto-detected).
    "windows-11" = {
      os        = "windows"
      method    = "iso"
      prepare   = "none"
      file_name = "Win11_25H2_English_x64_v2.img"
      ostype    = "win11"
    }
    # Prebuilt images imported verbatim, with NO cloud-init (os = "none").
    # The file is named after the SOURCE installer ISO (stem + .img). Place the
    # installed disk on the image storage as `<name>.img` (prepare "none"); the
    # content may be qcow2/raw/vhdx/vmdk and is auto-detected at import.
    "truenas-scale" = {
      os        = "none"
      method    = "iso"
      prepare   = "none"
      file_name = "TrueNAS-SCALE-25.10.7.img"
      ostype    = "l26"
    }
    "openwrt" = {
      os        = "none"
      method    = "iso"
      prepare   = "none"
      file_name = "openwrt-pve-x86-64-generic-ext4-combined.img"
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
      for img in values(var.vm_images) : contains(["none", "xz", "tar-qcow2"], img.prepare)
    ])
    error_message = "vm_images.<name>.prepare must be 'none' (prebuilt), 'xz' (.xz archive) or 'tar-qcow2' (.tar.xz with disk.raw). File-format conversion is unnecessary: place the disk as `.img` and PVE auto-detects its format."
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : contains(["debian", "rhel", "suse", "arch", "kali", "freebsd", "nixos", "windows", "none"], img.os)
    ])
    error_message = "vm_images.<name>.os must be one of: debian, rhel, suse, arch, kali, freebsd, nixos, windows, none."
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : img.prepare == "none" || try(img.url, "") != "" || try(img.mirror_path, "") != ""
    ])
    error_message = "vm_images.<name>: a non-'none' prepare requires a download source (either `url` or `mirror_path`)."
  }
  validation {
    condition = alltrue([
      for img in values(var.vm_images) : img.prepare == "none" || try(img.archive_name, "") != ""
    ])
    error_message = "vm_images.<name>: a non-'none' prepare requires archive_name."
  }
}
