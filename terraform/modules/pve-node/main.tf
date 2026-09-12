# Resources for one PVE node. The provider is injected by the root module
# (aliased per node in standalone mode; the default provider in cluster mode).

locals {
  # Effective per-VM credentials: per-VM override > shared default. Null means
  # "unset" (coalesce falls through); an explicit [] overrides admin_groups to
  # "no supplementary groups".
  vm_admin = {
    for name, vm in var.vms : name => {
      admin_user      = coalesce(vm.admin_user, var.admin_user, "")
      admin_pass      = coalesce(vm.admin_pass, var.admin_pass, "")
      admin_groups    = coalesce(vm.admin_groups, var.vm_defaults.admin_groups)
      ssh_pubkey_file = coalesce(vm.ssh_pubkey_file, var.vm_defaults.ssh_pubkey_file, "")
    }
  }

  # Resolve the public-key file to its contents (empty => no key on the VM).
  vm_ssh_pubkey = {
    for name, admin in local.vm_admin : name => admin.ssh_pubkey_file != "" ? trimspace(file(admin.ssh_pubkey_file)) : ""
  }

  # Effective sshd hardening per VM: per-VM override > shared default > false.
  vm_harden = {
    for name, vm in var.vms : name => coalesce(vm.sshd_hardening_enabled, var.vm_defaults.sshd_hardening_enabled, false)
  }

  # Effective DNS per VM: per-VM override > vm_defaults.dns.
  vm_dns = {
    for name, vm in var.vms : name => coalesce(vm.dns, var.vm_defaults.dns)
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

  # (vm_id) values to precheck on this node.
  node_template_ids = distinct([for name, vm in var.vms : var.node.templates[vm.template].vm_id])

  # cloud-init accepts comma-separated groups as well as a list; fragments are
  # pre-rendered here (plain ${var} scalars) so the .tpl stays free of %{ }
  # template directives and remains valid YAML for linting.
  user_data = {
    for name, admin in local.vm_admin : name => {
      groups_csv       = join(", ", admin.admin_groups)
      ssh_key_fragment = local.vm_ssh_pubkey[name] != "" ? "\n    ssh_authorized_keys:\n      - ${local.vm_ssh_pubkey[name]}\n" : ""
      harden_fragment  = (local.vm_harden[name] && local.vm_ssh_pubkey[name] != "") ? "\nwrite_files:\n  - path: /etc/ssh/sshd_config.d/99-security-hardening.conf\n    content: |\n      PasswordAuthentication no\n      PermitRootLogin prohibit-password\nruncmd:\n  - systemctl restart ssh\n" : ""
    }
  }
}

# --- Per-VM cloud-init user-data snippet --------------------------------------
# Rendered from user-data.yaml.tpl, uploaded as a PVE snippet and attached to
# the VM. IP config / DNS stay inline on the VM resource.

resource "proxmox_virtual_environment_file" "user_data" {
  for_each = var.vms

  content_type = "snippets"
  datastore_id = var.snippet_storage_id
  node_name    = var.node_name

  source_raw {
    file_name = "${each.key}-user-data.yaml"
    data = templatefile("${path.module}/../../user-data.yaml.tpl", {
      vm_name          = each.key
      admin_user       = local.vm_admin[each.key].admin_user
      admin_pass       = local.vm_admin[each.key].admin_pass
      groups_csv       = local.user_data[each.key].groups_csv
      ssh_key_fragment = local.user_data[each.key].ssh_key_fragment
      harden_fragment  = local.user_data[each.key].harden_fragment
    })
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
      user="${var.ssh_username}"
      host="${var.node.host}"
      ok=1
      for id in ${join(" ", [for id in local.node_template_ids : tostring(id)])}; do
        if ! ssh -o BatchMode=yes -o ConnectTimeout=5 $${user}@$${host} \
            "qm status $${id} >/dev/null 2>&1"; then
          echo "ERROR: template vm_id $${id} missing on node ${var.node_name} ($${host}) — run 'make ans-templates' first" >&2
          ok=0
        fi
      done
      [ "$$ok" -eq 1 ] || exit 1
      echo "template precheck OK for node ${var.node_name}"
    EOT
  }
}

# --- Per-VM VM resource -------------------------------------------------------

resource "proxmox_virtual_environment_vm" "this" {
  for_each = var.vms

  depends_on = [terraform_data.template_precheck]

  name      = each.key
  node_name = var.node_name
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

  agent {
    enabled = true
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

# --- PVE RBAC (once per independent API: every standalone node, one in a cluster)
# Terraform owns the PAM-user grants; the bootstrap token is created by Ansible
# day-0 and adopted here.

resource "proxmox_virtual_environment_user" "ansible" {
  count = var.manage_rbac ? 1 : 0

  user_id = "ansible@pam"
  comment = "Automation user (host OS user created by Ansible)"
  enabled = true
}

resource "proxmox_acl" "ansible_admin" {
  count = var.manage_rbac ? 1 : 0

  user_id = proxmox_virtual_environment_user.ansible[0].user_id
  role_id = "PVEAdmin"
  path    = "/"
}

resource "proxmox_virtual_environment_user" "admin" {
  count = var.manage_rbac && var.admin_user != "" ? 1 : 0

  user_id = "${var.admin_user}@pam"
  comment = "Operator daily-driver (host OS user created by Ansible)"
  enabled = true
}

resource "proxmox_acl" "admin_administrator" {
  count = var.manage_rbac && var.admin_user != "" ? 1 : 0

  user_id = proxmox_virtual_environment_user.admin[0].user_id
  role_id = "Administrator"
  path    = "/"
}

# Adopt the terraform@pve bootstrap token (created by Ansible day-0) so
# Terraform owns its lifecycle going forward.
resource "proxmox_user_token" "terraform_bootstrap" {
  count = var.manage_rbac ? 1 : 0

  user_id    = "terraform@pve"
  token_name = "terraform"
}
