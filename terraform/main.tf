# Day 0-1: create VMs from cloud-init templates (built by the pve role
# templates slice on the PVE host). Per-VM backup jobs and PVE RBAC are also
# managed by Terraform (proxmox_backup_job / proxmox_acl). The provider's SSH
# access uses the dedicated `terraform` user (key-only, NOPASSWD sudo).
#
# Single flat configuration (no environments/ modules split — this project
# manages exactly one PVE host and one VM fleet). Each vms map entry gets its
# own cloud-init user-data snippet + VM resource via for_each.

locals {
  # Effective per-VM credentials: explicit override > shared default.
  vm_admin = {
    for name, vm in var.vms : name => {
      admin_user   = vm.admin_user != "" ? vm.admin_user : var.common_admin_user
      admin_pass   = vm.admin_pass != "" ? vm.admin_pass : var.common_admin_pass
      admin_groups = length(vm.admin_groups) > 0 ? vm.admin_groups : var.common_admin_groups
      ssh_pubkey   = vm.ssh_pubkey_file != "" ? trimspace(file(vm.ssh_pubkey_file)) : (var.common_ssh_pubkey_file != "" ? trimspace(file(var.common_ssh_pubkey_file)) : "")
    }
  }

  # Template each VM clones from. vms.<name>.template is REQUIRED; the entry is
  # selected by matching its `node` to the VM's node_name. Missing template name
  # or missing node entry surfaces as a natural Terraform lookup error (the
  # terraform_data.template_precheck below reports missing templates clearly).
  vm_template = {
    for name, vm in var.vms : name => {
      for t in var.templates[vm.template] : t.node => t
    }[vm.node_name]
  }

  # Nodes referenced by the fleet (used to precheck each node's templates).
  fleet_nodes = distinct([for name, vm in var.vms : vm.node_name])

  # The set of (node, vm_id) pairs to precheck on each node.
  node_template_ids = {
    for node in local.fleet_nodes : node =>
    distinct([for name, vm in var.vms :
    local.vm_template[name].vm_id if vm.node_name == node])
  }

  # PVE host for the SSH template precheck. In multi-node setups resolve each
  # node's host from proxmox_nodes; otherwise fall back to proxmox_host (which
  # itself defaults to the endpoint hostname).
  default_host = var.proxmox_host != "" ? var.proxmox_host : regex("^https?://([^:/]+)", var.proxmox_endpoint)[0]

  node_host = {
    for node in local.fleet_nodes : node => lookup(var.proxmox_nodes, node, local.default_host)
  }

  # cloud-init accepts comma-separated groups as well as a list; fragments are
  # pre-rendered here (plain ${var} scalars) so the .tpl stays free of %{ }
  # template directives and remains valid YAML for linting.
  user_data = {
    for name, admin in local.vm_admin : name => {
      groups_csv = join(", ", admin.admin_groups)
      ssh_key_fragment = admin.ssh_pubkey != "" ? (
        "\n" +
        "    ssh_authorized_keys:\n" +
        "      - ${admin.ssh_pubkey}\n"
      ) : ""
      harden_fragment = ((var.vms[name].sshd_harden_enable || var.common_sshd_harden_enable) && admin.ssh_pubkey != "") ? (
        "\n" +
        "write_files:\n" +
        "  - path: /etc/ssh/sshd_config.d/99-security-hardening.conf\n" +
        "    content: |\n" +
        "      PasswordAuthentication no\n" +
        "      PermitRootLogin prohibit-password\n" +
        "runcmd:\n" +
        "  - systemctl restart ssh\n"
      ) : ""
    }
  }
}

# --- Per-VM cloud-init user-data snippet -------------------------------- ----
# Rendered from the shared template, uploaded as a PVE snippet and attached via
# user_data_file_id. ip_config/dns stay inline on the VM resource
# (provider-managed, reliable); hostname is rendered explicitly here because
# custom user-data overrides the PVE-injected local-hostname.

resource "proxmox_virtual_environment_file" "user_data" {
  for_each = var.vms

  content_type = "snippets"
  datastore_id = var.snippet_datastore_id
  node_name    = each.value.node_name

  source_raw {
    file_name = "${each.key}-user-data.yaml"
    data = templatefile("${path.module}/user-data.yaml.tpl", {
      vm_name          = each.key
      admin_user       = local.vm_admin[each.key].admin_user
      admin_pass       = local.vm_admin[each.key].admin_pass
      groups_csv       = local.user_data[each.key].groups_csv
      ssh_key_fragment = local.user_data[each.key].ssh_key_fragment
      harden_fragment  = local.user_data[each.key].harden_fragment
    })
  }
}

# --- Per-VM VM resource (clone from the per-VM template) ----------------- ----
#
# Templates are built OUTSIDE Terraform by the pve role (make ans-templates);
# the precheck below fails the apply with a clear message if a referenced
# template vm_id does not exist yet, instead of a confusing clone error.

resource "terraform_data" "template_precheck" {
  input = {
    templates = var.templates
    vms       = var.vms
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = <<-EOT
      set -euo pipefail
      user="${var.proxmox_ssh_username}"
      ok=1
      %{for node in local.fleet_nodes}
      host="${local.node_host[node]}"
      for id in ${join(" ", [for id in local.node_template_ids[node] : tostring(id)])}; do
        if ! ssh -o BatchMode=yes -o ConnectTimeout=5 $${user}@$${host} \
            "qm status $${id} >/dev/null 2>&1"; then
          echo "ERROR: template vm_id $${id} missing on node ${node} ($${host}) — run 'make ans-templates' first" >&2
          ok=0
        fi
      done
      %{endfor}
      [ "$$ok" -eq 1 ] || exit 1
      echo "template precheck OK"
    EOT
  }
}

resource "proxmox_virtual_environment_vm" "this" {
  for_each = var.vms

  depends_on = [terraform_data.template_precheck]

  name      = each.key
  node_name = each.value.node_name
  vm_id     = each.value.vm_id
  tags      = concat(["vm_base"], each.value.tags)
  on_boot   = each.value.on_boot

  clone {
    vm_id        = local.vm_template[each.key].vm_id
    datastore_id = local.vm_template[each.key].datastore_id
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
    datastore_id = each.value.disk_datastore_id
    interface    = "scsi0"
    size         = each.value.disk_size_gb
    discard      = "on"
    iothread     = false
  }

  network_device {
    bridge  = each.value.bridge
    vlan_id = each.value.vlan_id
    model   = "virtio"
  }

  initialization {
    ip_config {
      ipv4 {
        address = each.value.ip_cidr
        gateway = each.value.gateway
      }
    }
    dns {
      domain  = var.dns.domain
      servers = var.dns.servers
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

# --- PVE RBAC (managed by Terraform; the terraform@pve bootstrap token is ---
# --- created by Ansible day-0 and `terraform import`ed below) -----------------

resource "proxmox_virtual_environment_user" "ansible" {
  user_id = "ansible@pam"
  comment = "Automation user (host OS user created by Ansible)"
  enabled = true
}

resource "proxmox_acl" "ansible_admin" {
  user_id = proxmox_virtual_environment_user.ansible.user_id
  role_id = "PVEAdmin"
  path    = "/"
}

resource "proxmox_virtual_environment_user" "admin" {
  count   = var.common_admin_user != "" ? 1 : 0
  user_id = "${var.common_admin_user}@pam"
  comment = "Operator daily-driver (host OS user created by Ansible)"
  enabled = true
}

resource "proxmox_acl" "admin_administrator" {
  count   = var.common_admin_user != "" ? 1 : 0
  user_id = proxmox_virtual_environment_user.admin[0].user_id
  role_id = "Administrator"
  path    = "/"
}

# The terraform@pve bootstrap token was created by Ansible (rbac slice). Adopt
# it here so Terraform owns the resource lifecycle going forward.
resource "proxmox_user_token" "terraform_bootstrap" {
  user_id    = "terraform@pve"
  token_name = "terraform"
}