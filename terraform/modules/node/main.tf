# Resources for one PVE node. The provider is injected by the root module
# (aliased per node in standalone mode; the default provider in cluster mode).
#
# VMs are created straight from the base image catalog (`var.images`): a
# download/import for uncompressed qcow2 images, or an iso-storage `file_id`
# import for archives that are prepared on the host (or prebuilt, e.g. NixOS).
# There is NO PVE template and NO clone. All first-boot customization lives in
# the cloud-init user-data rendered per OS family.

locals {
  # Effective per-VM credentials: per-VM override > shared default. `null`
  # means "unset"; an explicit "" / [] is honored as an override (note:
  # coalesce() would skip "" and would error when every argument is empty, so
  # use explicit null checks here).
  vm_admin = {
    for name, vm in var.vms : name => {
      admin_user      = vm.admin_user != null ? vm.admin_user : var.admin_user
      admin_pass      = vm.admin_pass != null ? vm.admin_pass : var.admin_pass
      admin_groups    = local.vm_admin_groups[name]
      shell           = local.vm_shell[name]
      ssh_pubkey_file = vm.ssh_pubkey_file != null ? vm.ssh_pubkey_file : (var.vm_defaults.ssh_pubkey_file != null ? var.vm_defaults.ssh_pubkey_file : "")
    }
  }

  # Image entry + OS family per VM.
  vm_image = { for name, vm in var.vms : name => var.images[vm.image] }
  vm_os    = { for name, vm in var.vms : name => var.images[vm.image].os }

  # Per-family defaults (groups / shell / base packages). A per-VM `packages`
  # override or a fleet-wide `vm_defaults.admin_groups` / `shell` win.
  os_family = {
    debian = {
      groups   = ["sudo"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
    }
    rhel = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["epel-release", "sudo", "qemu-guest-agent", "wget", "curl", "vim-enhanced", "htop", "rsync", "ca-certificates"]
    }
    suse = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
    }
    arch = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
    }
    kali = {
      groups   = ["sudo"]
      shell    = "/bin/bash"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca-certificates"]
    }
    freebsd = {
      groups   = ["wheel"]
      shell    = "/bin/sh"
      packages = ["sudo", "qemu-guest-agent", "wget", "curl", "vim", "htop", "rsync", "ca_root_nss"]
    }
    nixos = {
      groups   = ["wheel"]
      shell    = "/bin/bash"
      packages = []
    }
    windows = {
      # cloudbase-init does not consume these, but the local needs a value.
      groups   = ["Administrators"]
      shell    = "cmd.exe"
      packages = []
    }
    none = {
      # No cloud-init at all (TrueNAS, OpenWrt, ...). The image is imported
      # verbatim; no cloud-init drive and no user-data are injected.
      groups   = []
      shell    = ""
      packages = []
    }
  }

  vm_admin_groups = {
    for name, vm in var.vms : name => (
      vm.admin_groups != null
      ? vm.admin_groups
      : (var.vm_defaults.admin_groups != null ? var.vm_defaults.admin_groups : local.os_family[local.vm_os[name]].groups)
    )
  }
  vm_shell = {
    for name, vm in var.vms : name => (
      vm.shell != null
      ? vm.shell
      : (var.vm_defaults.shell != null ? var.vm_defaults.shell : local.os_family[local.vm_os[name]].shell)
    )
  }
  vm_packages = {
    for name, vm in var.vms : name => (
      vm.packages != null
      ? vm.packages
      : local.os_family[local.vm_os[name]].packages
    )
  }

  # Resolve the public-key file to its contents (empty => no key on the VM).
  vm_ssh_pubkey = {
    for name, admin in local.vm_admin : name => admin.ssh_pubkey_file != "" ? trimspace(file(admin.ssh_pubkey_file)) : ""
  }

  # Effective root identity per VM: per-VM `root_pass` / `root_ssh_pubkey_file`
  # > shared `root_pass` / `vm_defaults.root_ssh_pubkey_file` > the admin's
  # `ssh_pubkey_file` (root and admin share the same key by convention).
  vm_root = {
    for name, vm in var.vms : name => {
      root_pass = vm.root_pass != null ? vm.root_pass : var.root_pass
      root_ssh_pubkey_file = (
        vm.root_ssh_pubkey_file != null
        ? vm.root_ssh_pubkey_file
        : (var.vm_defaults.root_ssh_pubkey_file != null
          ? var.vm_defaults.root_ssh_pubkey_file
        : local.vm_admin[name].ssh_pubkey_file)
      )
    }
  }

  vm_root_ssh_pubkey = {
    for name, root in local.vm_root : name => root.root_ssh_pubkey_file != "" ? trimspace(file(root.root_ssh_pubkey_file)) : ""
  }

  # Effective root SSH login policy per VM (prohibit-password | no).
  vm_permit_root_login = {
    for name, vm in var.vms : name => coalesce(vm.permit_root_login, var.vm_defaults.permit_root_login, "prohibit-password")
  }
  vm_root_login_allowed = {
    for name, policy in local.vm_permit_root_login : name => policy != "no"
  }

  # Root key actually installed: only when root login is allowed AND a key is
  # configured. With `no` the configured root key is deliberately ignored (no
  # dormant credential for a disabled login path).
  vm_root_key = {
    for name, root in local.vm_root : name => (local.vm_root_login_allowed[name] && local.vm_root_ssh_pubkey[name] != "") ? local.vm_root_ssh_pubkey[name] : ""
  }

  # A VM gets sshd hardening only when it has at least one authorized key
  # (admin or root); otherwise hardening would lock everyone out.
  vm_has_key = {
    for name, admin in local.vm_admin : name => local.vm_ssh_pubkey[name] != "" || local.vm_root_key[name] != ""
  }

  # Effective sshd hardening per VM: per-VM override > shared default > false.
  vm_harden = {
    for name, vm in var.vms : name => coalesce(vm.sshd_hardening_enabled, var.vm_defaults.sshd_hardening_enabled, false)
  }

  # Effective DNS per VM: per-VM override > vm_defaults.dns > built-in default.
  vm_dns = {
    for name, vm in var.vms : name => {
      domain = coalesce(
        try(vm.dns.domain, null),
        try(var.vm_defaults.dns.domain, null),
        "lan",
      )
      servers = coalesce(
        try(vm.dns.servers, null),
        try(var.vm_defaults.dns.servers, null),
        [],
      )
    }
  }

  # Effective disk storage per VM: per-VM override > this node's storage_id
  # (required; no default is applied).
  vm_storage = {
    for name, vm in var.vms : name => vm.disk_storage_id != "" ? vm.disk_storage_id : var.node.storage_id
  }

  # Effective console per VM: per-VM override > vm_defaults.console > built-in.
  # `spice` selects the display device (qxl => SPICE, else `vga` => VNC/noVNC);
  # `xtermjs` is the independent serial device and coexists with either.
  vm_console = {
    for name, vm in var.vms : name => {
      xtermjs = try(vm.console.xtermjs, null) != null ? vm.console.xtermjs : var.vm_defaults.console.xtermjs
      spice   = try(vm.console.spice, null) != null ? vm.console.spice : var.vm_defaults.console.spice
    }
  }
  # Display: qxl => SPICE; otherwise VGA, whose VNC clipboard is always on.
  vm_vga = { for name, c in local.vm_console : name => c.spice ? "qxl" : "std" }

  # Images referenced by this node's VMs.
  used_images = distinct([for name, vm in var.vms : vm.image])
  import_images = {
    for k, img in var.images : k => img
    if contains(local.used_images, k) && img.method == "import"
  }
  prepare_images = {
    for k, img in var.images : k => img
    if contains(local.used_images, k) && img.method == "iso" && img.prepare != "none"
  }
  # Prebuilt images: method=iso + prepare=none. They are NOT downloaded by
  # Terraform, so they must already exist on the image storage; image_precheck
  # verifies this and fails with an actionable message.
  prebuilt_images = {
    for k, img in var.images : k => img
    if contains(local.used_images, k) && img.method == "iso" && img.prepare == "none"
  }
  needs_import   = length(local.import_images) > 0
  needs_prepare  = length(local.prepare_images) > 0
  needs_prebuilt = length(local.prebuilt_images) > 0

  vm_ostype = { for name, vm in var.vms : name => var.images[vm.image].ostype }

  # Passwords are hashed (SHA-512 crypt) via a deterministic per-VM salt so the
  # cloud-init snippet carries ONLY the hash, never the plaintext. Empty
  # password => empty hash. See `data.external.*_password` below.
  vm_admin_pass_hash = {
    for name, vm in var.vms : name => try(data.external.admin_password[name].result.hash, "")
  }
  vm_root_pass_hash = {
    for name, vm in var.vms : name => try(data.external.root_password[name].result.hash, "")
  }

  # cloud-init user-data is rendered per OS family. It carries the full
  # first-boot customization that used to be baked into the PVE template
  # (timezone, mirror, packages, qemu-guest-agent, machine-id) plus the
  # users/keys/sshd-hardening that Terraform always injected.
  user_data = {
    for name, admin in local.vm_admin : name => (
      local.vm_os[name] == "none" ? "" : templatefile(
        "${path.module}/user_data/${local.vm_os[name]}.yaml.tftpl",
        {
          hostname           = name
          timezone           = var.timezone
          ntp_servers        = var.ntp_servers
          mirror_root        = trimsuffix(var.vm_mirror_root, "/")
          packages           = local.vm_packages[name]
          admin_user         = admin.admin_user
          admin_pass         = admin.admin_pass
          admin_pass_hash    = local.vm_admin_pass_hash[name]
          admin_groups       = join(", ", admin.admin_groups)
          admin_groups_json  = jsonencode(admin.admin_groups)
          shell              = admin.shell
          root_pass          = local.vm_root[name].root_pass
          root_pass_hash     = local.vm_root_pass_hash[name]
          admin_ssh_key      = local.vm_ssh_pubkey[name]
          root_ssh_key       = local.vm_root_key[name]
          root_login_allowed = local.vm_root_login_allowed[name]
          permit_root_login  = local.vm_permit_root_login[name]
          hardening          = local.vm_has_key[name] && local.vm_harden[name]
        }
      )
    )
  }
}

# --- Password hashing (snippet stores only the SHA-512 crypt hash) ------------
# Runs on the control node (needs python3 + openssl). The per-VM salt is derived
# from the VM name, so the hash is stable across plans.
data "external" "admin_password" {
  # for_each keys must not derive from sensitive values, so key on the VM map
  for_each = var.vms

  program = ["python3", "${path.module}/scripts/hash_password.py"]
  query = {
    password = local.vm_admin[each.key].admin_pass
    salt     = substr(sha256(each.key), 0, 16)
  }
}

data "external" "root_password" {
  for_each = var.vms

  program = ["python3", "${path.module}/scripts/hash_password.py"]
  query = {
    password = local.vm_root[each.key].root_pass
    salt     = substr(sha256(each.key), 0, 16)
  }
}

# --- On-host image preparation ------------------------------------------------
# Precheck: the image storage must expose 'Import' (for method=import), the PVE
# host needs qemu-img + a directory storage path (for prepare != none), and any
# prebuilt image (prepare = "none") must already exist on the image storage.

resource "terraform_data" "image_precheck" {
  count = length(var.vms) > 0 ? 1 : 0

  # Re-run whenever the node/storage OR the set of used images changes, so a
  # newly referenced prebuilt image is actually checked.
  triggers_replace = [
    var.node_hostname,
    var.image_storage_id,
    join(",", sort(local.used_images)),
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      ssh_opts="-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new"
      storage_json=$(ssh $ssh_opts ${var.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage_id} --output-format json")
      %{if local.needs_import}
      printf '%s' "$storage_json" | grep -q 'import' \
        || { echo "ERROR: storage '${var.image_storage_id}' has no 'import' content — enable it (Datacenter > Storage)." >&2; exit 1; }
      %{endif}
      %{if local.needs_prepare}
      ssh $ssh_opts ${var.ssh_user}@${var.node.host} "command -v qemu-img >/dev/null" \
        || { echo "ERROR: qemu-img missing on ${var.node.host} (needed to prepare images)." >&2; exit 1; }
      printf '%s' "$storage_json" | grep -q '"path"' \
        || { echo "ERROR: storage '${var.image_storage_id}' is not a directory storage (iso preparation needs a path)." >&2; exit 1; }
      %{endif}
      %{if local.needs_prebuilt}
      printf '%s' "$storage_json" | grep -q '"path"' \
        || { echo "ERROR: storage '${var.image_storage_id}' is not a directory storage (prebuilt images need a path)." >&2; exit 1; }
      iso_root=$(printf '%s' "$storage_json" | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      %{for k, img in local.prebuilt_images}
      ssh $ssh_opts ${var.ssh_user}@${var.node.host} "test -f \"$iso_root/template/iso/${img.file_name}\"" \
        || { echo "ERROR: prebuilt image for '${k}' not found: <${var.image_storage_id}>:iso/${img.file_name} (expected at $iso_root/template/iso/${img.file_name} on ${var.node_hostname})." >&2; \
             echo "       Place the file there, or point vm_images[\"${k}\"] at a URL with a host-side prepare mode: \"vhdx-qcow2\", \"vmdk-qcow2\", \"xz\" (single .xz image) or \"tar-qcow2\" (.tar.xz archive). These run on the PVE host, not via the provider." >&2; exit 1; }
      %{endfor}
      %{endif}
      echo "image precheck OK on ${var.node_hostname}"
    EOT
  }
}

# --- Image downloads ----------------------------------------------------------

resource "proxmox_virtual_environment_download_file" "image_import" {
  for_each = local.import_images

  content_type   = "import"
  datastore_id   = var.image_storage_id
  node_name      = var.node_hostname
  url            = each.value.url
  file_name      = each.value.file_name
  upload_timeout = 1800

  depends_on = [terraform_data.image_precheck]
}

# --- Image preparation --------------------------------------------------------
# Prepared images (method=iso, prepare != none) are downloaded AND converted
# entirely on the PVE host, then the downloaded archive is deleted so only the
# final disk remains. (The archive is NOT a Terraform resource, so it cannot
# linger or drift.)
resource "terraform_data" "image_prepare" {
  for_each = local.prepare_images

  depends_on = [terraform_data.image_precheck]

  # Re-run when the image definition changes.
  triggers_replace = [
    each.key,
    try(each.value.url, ""),
    each.value.prepare,
    each.value.file_name,
    try(each.value.archive_name, ""),
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      ssh_opts="-o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new"
      iso_root=$(ssh $ssh_opts ${var.ssh_user}@${var.node.host} \
        "sudo -n pvesh get /storage/${var.image_storage_id} --output-format json" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["path"])')
      iso_dir="$iso_root/template/iso"
      ssh $ssh_opts ${var.ssh_user}@${var.node.host} \
        "sudo -n bash -c 'set -e; cd \"$iso_dir\"; \
         rm -f \"${each.value.file_name}\" \"${each.value.archive_name}\" disk.raw; \
         curl -fL --retry 3 --retry-delay 5 --connect-timeout 15 -o \"${each.value.archive_name}\" \"${each.value.url}\"; \
         %{if each.value.prepare == "xz"}xz -dc \"${each.value.archive_name}\" > \"${each.value.file_name}\"; \
         %{endif}%{if each.value.prepare == "tar-qcow2"}tar -xf \"${each.value.archive_name}\"; qemu-img convert -f raw -O qcow2 disk.raw \"${each.value.file_name}\"; rm -f disk.raw; \
         %{endif}%{if each.value.prepare == "vhdx-qcow2"}qemu-img convert -f vhdx -O qcow2 \"${each.value.archive_name}\" \"${each.value.file_name}\"; \
         %{endif}%{if each.value.prepare == "vmdk-qcow2"}qemu-img convert -f vmdk -O qcow2 \"${each.value.archive_name}\" \"${each.value.file_name}\"; \
         %{endif}rm -f \"${each.value.archive_name}\" disk.raw; \
         qemu-img info \"${each.value.file_name}\" >/dev/null'"
      echo "prepared ${each.value.file_name} on ${var.node_hostname} (archive removed)"
    EOT
  }
}

# --- Cloud-init snippets ------------------------------------------------------

resource "proxmox_virtual_environment_file" "user_data" {
  for_each = { for name, vm in var.vms : name => vm if local.vm_os[name] != "none" }

  content_type = "snippets"
  datastore_id = var.snippet_storage_id
  node_name    = var.node_hostname

  source_raw {
    file_name = "${each.key}-user-data.yaml"
    data      = local.user_data[each.key]
  }
}

# FreeBSD 15.1 uses nuageinit, which only understands cloud-init network-config
# v2 (`ethernets`); PVE emits v1, which makes nuageinit crash and skip
# timezone/write_files/runcmd. Supply a v2 config per FreeBSD VM.
resource "proxmox_virtual_environment_file" "freebsd_network" {
  for_each = { for name, vm in var.vms : name => vm if local.vm_os[name] == "freebsd" }

  content_type = "snippets"
  datastore_id = var.snippet_storage_id
  node_name    = var.node_hostname

  source_raw {
    file_name = "${each.key}-network-config.yaml"
    data = yamlencode({
      version = 2
      ethernets = {
        vtnet0 = {
          dhcp4     = each.value.ip_cidr == ""
          addresses = each.value.ip_cidr != "" ? [each.value.ip_cidr] : []
          gateway4  = each.value.gateway
          nameservers = {
            addresses = local.vm_dns[each.key].servers
            search    = [local.vm_dns[each.key].domain]
          }
        }
      }
    })
  }
}

# --- Per-VM VM resource -------------------------------------------------------

resource "proxmox_virtual_environment_vm" "this" {
  for_each = var.vms

  depends_on = [
    terraform_data.image_precheck,
    terraform_data.image_prepare,
    proxmox_virtual_environment_file.user_data,
    proxmox_virtual_environment_file.freebsd_network,
  ]

  name            = each.key
  node_name       = var.node_hostname
  vm_id           = each.value.vm_id
  tags            = concat(["vm_base"], each.value.tags)
  on_boot         = each.value.on_boot
  bios            = each.value.bios
  machine         = "q35"
  stop_on_destroy = !each.value.agent_enabled

  # PVE resolves q35 to a versioned machine type for OVMF (pc-q35-<ver>+pveN);
  # ignore the resolved value so it does not show a perpetual in-place diff.
  lifecycle {
    ignore_changes = [machine]
  }

  operating_system {
    type = local.vm_ostype[each.key]
  }

  cpu {
    cores   = each.value.cores
    sockets = 1
    type    = "host"
  }

  memory {
    dedicated = each.value.memory_mb
  }

  disk {
    datastore_id = local.vm_storage[each.key]
    # method "import": uncompressed image downloaded as import content.
    import_from = local.vm_image[each.key].method == "import" ? proxmox_virtual_environment_download_file.image_import[each.value.image].id : null
    # method "iso": prepared/prebuilt disk on an iso-content storage.
    file_id   = local.vm_image[each.key].method == "iso" ? "${var.image_storage_id}:iso/${local.vm_image[each.key].file_name}" : null
    interface = "scsi0"
    size      = each.value.disk_size_gb
    discard   = "on"
    iothread  = false
  }

  # UEFI firmware ("ovmf") needs an EFI vars disk; created automatically.
  # `pre_enrolled_keys` enables Secure Boot (required by Windows 11).
  dynamic "efi_disk" {
    for_each = each.value.bios == "ovmf" ? [1] : []
    content {
      datastore_id      = local.vm_storage[each.key]
      file_format       = "raw"
      type              = "4m"
      pre_enrolled_keys = true
    }
  }

  # Optional TPM 2.0 state device (Windows 11). Version can only be set at
  # creation time, so changing `tpm` forces a replacement (documented).
  dynamic "tpm_state" {
    for_each = each.value.tpm ? [1] : []
    content {
      datastore_id = local.vm_storage[each.key]
      version      = "v2.0"
    }
  }

  # Optional PCI(e) passthrough (e.g. GPU for the docker host). The host must
  # already bind the device to vfio-pci (pve role passthrough slice).
  dynamic "hostpci" {
    for_each = each.value.hostpci
    content {
      device  = hostpci.value.device
      id      = hostpci.value.id != "" ? hostpci.value.id : null
      mapping = hostpci.value.mapping != "" ? hostpci.value.mapping : null
      pcie    = hostpci.value.pcie
      xvga    = hostpci.value.xvga
      rombar  = hostpci.value.rombar
    }
  }

  network_device {
    bridge  = each.value.bridge
    vlan_id = each.value.vlan_id
    model   = "virtio"
  }

  # No cloud-init at all for os="none" (TrueNAS/OpenWrt): no drive, no user-data.
  dynamic "initialization" {
    for_each = local.vm_os[each.key] == "none" ? [] : [1]
    content {
      # FreeBSD gets a v2 network-config; everyone else uses inline ip/dns.
      dynamic "ip_config" {
        for_each = local.vm_os[each.key] == "freebsd" ? [] : [1]
        content {
          ipv4 {
            # Empty ip_cidr => DHCP (no static gateway).
            address = each.value.ip_cidr != "" ? each.value.ip_cidr : "dhcp"
            gateway = each.value.ip_cidr != "" ? each.value.gateway : null
          }
        }
      }
      dynamic "dns" {
        for_each = local.vm_os[each.key] == "freebsd" ? [] : [1]
        content {
          domain  = local.vm_dns[each.key].domain
          servers = local.vm_dns[each.key].servers
        }
      }
      user_data_file_id    = "${var.snippet_storage_id}:snippets/${each.key}-user-data.yaml"
      network_data_file_id = local.vm_os[each.key] == "freebsd" ? "${var.snippet_storage_id}:snippets/${each.key}-network-config.yaml" : null
    }
  }

  vga {
    type = local.vm_vga[each.key]
  }

  dynamic "serial_device" {
    for_each = local.vm_console[each.key].xtermjs ? [1] : []
    content {
      device = "socket"
    }
  }

  dynamic "audio_device" {
    for_each = local.vm_console[each.key].spice ? [1] : []
    content {
      device  = "ich9-intel-hda"
      driver  = "spice"
      enabled = true
    }
  }

  agent {
    enabled = each.value.agent_enabled
  }

  startup {
    order = each.value.startup_order
  }
}

# --- Per-VM backup jobs (one proxmox_backup_job per VM that declares backup) --

resource "proxmox_backup_job" "this" {
  for_each = { for name, vm in var.vms : name => vm if vm.backup != null }

  id       = "${each.key}-backup"
  schedule = each.value.backup.schedule
  storage  = each.value.backup.storage
  vmid     = [proxmox_virtual_environment_vm.this[each.key].vm_id]

  mode     = "snapshot"
  compress = "zstd"
  prune_backups = {
    keep-daily   = tostring(each.value.backup.keep_daily)
    keep-weekly  = tostring(each.value.backup.keep_weekly)
    keep-monthly = tostring(each.value.backup.keep_monthly)
  }
}

# PVE RBAC is owned entirely by Ansible (day-0 `rbac` slice): the terraform@pve
# bootstrap token AND the operator <host_admin_user>@pam identity. Terraform only
# consumes the token (api_token) to manage VMs/snippets/backups — it does NOT
# create users/ACLs/tokens, so there is no import/self-reference problem.
