# Resources for one PVE node. The provider is injected by the root module
# (aliased per node in standalone mode; the default provider in cluster mode).

locals {
  # Effective per-VM credentials: per-VM override > shared default. `null`
  # means "unset"; an explicit "" / [] is honored as an override (note:
  # coalesce() would skip "" and would error when every argument is empty, so
  # use explicit null checks here).
  vm_admin = {
    for name, vm in var.vms : name => {
      admin_user      = vm.admin_user != null ? vm.admin_user : var.admin_user
      admin_pass      = vm.admin_pass != null ? vm.admin_pass : var.admin_pass
      admin_groups    = vm.admin_groups != null ? vm.admin_groups : var.vm_defaults.admin_groups
      shell           = vm.shell != null ? vm.shell : var.vm_defaults.shell
      ssh_pubkey_file = vm.ssh_pubkey_file != null ? vm.ssh_pubkey_file : (var.vm_defaults.ssh_pubkey_file != null ? var.vm_defaults.ssh_pubkey_file : "")
    }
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
  # This is the SINGLE place the "lan" / [] defaults are defined (the variable
  # schemas deliberately leave the dns fields optional/nullable).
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

  # Template each VM clones from (looked up in this node's template table).
  vm_template = {
    for name, vm in var.vms : name => var.node.templates[vm.template]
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

  # (vm_id) values to precheck on this node.
  node_template_ids = distinct([for name, vm in var.vms : var.node.templates[vm.template].vm_id])

  # cloud-init user-data is built as a Terraform object and serialized with
  # yamlencode (guaranteed-valid YAML), prefixed with the required
  # `#cloud-config` marker. No string fragments / templatefile directives.
  # - the admin user entry exists only when admin_user is non-empty;
  # - a root entry is added when root has a key or a password (key-only root:
  #   the sshd hardening disables PasswordAuthentication);
  # - root is NOT disabled by cloud-init (`disable_root: false`) so its
  #   authorized_keys can take effect;
  # - plain_text_passwd (cloud-init hashes it) since the passwords are plaintext;
  # - sshd hardening only when the VM has at least one authorized key.
  user_data = {
    for name, admin in local.vm_admin : name => "#cloud-config\n${yamlencode({
      hostname     = name
      disable_root = false
      users = concat(
        admin.admin_user == "" ? [] : [merge(
          {
            name        = admin.admin_user
            groups      = admin.admin_groups
            shell       = admin.shell
            sudo        = "ALL=(ALL) ALL"
            lock_passwd = false
          },
          admin.admin_pass != "" ? { plain_text_passwd = admin.admin_pass } : {},
          local.vm_ssh_pubkey[name] != "" ? { ssh_authorized_keys = [local.vm_ssh_pubkey[name]] } : {},
        )],
        (local.vm_root_key[name] != "" || local.vm_root[name].root_pass != "") ? [merge(
          {
            name        = "root"
            lock_passwd = false
          },
          local.vm_root[name].root_pass != "" ? { plain_text_passwd = local.vm_root[name].root_pass } : {},
          local.vm_root_key[name] != "" ? { ssh_authorized_keys = [local.vm_root_key[name]] } : {},
        )] : [],
      )
      # write_files/runcmd are always present (empty when hardening is off) so
      # the object shape is constant and the conditional type-checks.
      write_files = (local.vm_has_key[name] && local.vm_harden[name]) ? [{
        path    = "/etc/ssh/sshd_config.d/99-security-hardening.conf"
        content = "PasswordAuthentication no\nPermitRootLogin ${local.vm_permit_root_login[name]}\n"
      }] : []
      runcmd = (local.vm_has_key[name] && local.vm_harden[name]) ? ["systemctl restart ssh"] : []
    })}"
  }
}

# --- Per-VM cloud-init user-data snippet --------------------------------------
# Built as a Terraform object (yamlencode), uploaded as a PVE snippet and
# attached to the VM. IP config / DNS stay inline on the VM resource.

resource "proxmox_virtual_environment_file" "user_data" {
  for_each = var.vms

  content_type = "snippets"
  datastore_id = var.snippet_storage_id
  node_name    = var.node_hostname

  source_raw {
    file_name = "${each.key}-user-data.yaml"
    data      = local.user_data[each.key]
  }
}

# --- Template precheck --------------------------------------------------------
# Templates are built OUTSIDE Terraform (`make ans-templates`); fail with a
# clear message if a referenced template vm_id does not exist on this node.

resource "terraform_data" "template_precheck" {
  count = length(var.vms) > 0 ? 1 : 0

  input = {
    vms       = var.vms
    templates = var.node.templates
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      user="${var.ssh_user}"
      host="${var.node.host}"
      ok=1
      for id in ${join(" ", [for id in local.node_template_ids : tostring(id)])}; do
        if ! ssh -o BatchMode=yes -o ConnectTimeout=5 $${user}@$${host} \
            "sudo -n qm status $${id} >/dev/null 2>&1"; then
          echo "ERROR: template vm_id $${id} missing on node ${var.node_hostname} ($${host}) — run 'make ans-templates' first" >&2
          ok=0
        fi
      done
      if ! ssh -o BatchMode=yes -o ConnectTimeout=5 $${user}@$${host} \
          "sudo -n pvesh get /storage/${var.snippet_storage_id} --output-format json" 2>/dev/null | grep -q 'snippets'; then
        echo "ERROR: snippet_storage_id '${var.snippet_storage_id}' is not a PVE storage with 'Snippets' content on node ${var.node_hostname} ($${host})" >&2
        ok=0
      fi
      [ "$${ok}" -eq 1 ] || exit 1
      echo "precheck OK for node ${var.node_hostname}"
    EOT
  }
}

# --- Per-VM VM resource -------------------------------------------------------

resource "proxmox_virtual_environment_vm" "this" {
  for_each = var.vms

  depends_on = [terraform_data.template_precheck]

  name      = each.key
  node_name = var.node_hostname
  vm_id     = each.value.vm_id
  tags      = concat(["vm_base"], each.value.tags)
  on_boot   = each.value.on_boot
  bios      = each.value.bios

  clone {
    vm_id        = local.vm_template[each.key].vm_id
    datastore_id = local.vm_template[each.key].storage_id
    retries      = local.vm_template[each.key].retries
    full         = true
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
    interface    = "scsi0"
    size         = each.value.disk_size_gb
    discard      = "on"
    iothread     = false
  }

  # UEFI firmware ("ovmf") needs an EFI vars disk; created automatically.
  dynamic "efi_disk" {
    for_each = each.value.bios == "ovmf" ? [1] : []
    content {
      datastore_id = local.vm_storage[each.key]
      file_format  = "raw"
      type         = "4m"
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

  initialization {
    ip_config {
      ipv4 {
        # Empty ip_cidr => DHCP (no static gateway).
        address = each.value.ip_cidr != "" ? each.value.ip_cidr : "dhcp"
        gateway = each.value.ip_cidr != "" ? each.value.gateway : null
      }
    }
    dns {
      domain  = local.vm_dns[each.key].domain
      servers = local.vm_dns[each.key].servers
    }
    user_data_file_id = proxmox_virtual_environment_file.user_data[each.key].id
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
