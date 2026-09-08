# cloud-init user-data snippet for the VM (users/groups/password/keys/hardening).
# Rendered per VM from the shared template; uploaded as a PVE snippet and
# attached via user_data_file_id. ip_config/dns stay inline on the VM resource
# (provider-managed, reliable); hostname is rendered explicitly here because
# custom user-data overrides the PVE-injected local-hostname.
#
# The .tpl stays free of Terraform %{ } template directives so it remains valid
# YAML for linting: conditionals/loops are pre-rendered into fragments here and
# injected as plain ${var} scalar values.

locals {
  # Effective per-VM credentials: explicit override > shared default.
  admin_user   = var.admin_user != "" ? var.admin_user : var.common_admin_user
  admin_pass   = var.admin_pass != "" ? var.admin_pass : var.common_admin_pass
  admin_groups = length(var.admin_groups) > 0 ? var.admin_groups : var.common_admin_groups
  ssh_pubkey   = var.ssh_pubkey_file != "" ? trimspace(file(var.ssh_pubkey_file)) : (var.common_ssh_pubkey_file != "" ? trimspace(file(var.common_ssh_pubkey_file)) : "")
  harden       = (var.sshd_harden_enable || var.common_sshd_harden_enable) && local.ssh_pubkey != ""

  # cloud-init accepts comma-separated groups as well as a list.
  groups_csv = join(", ", local.admin_groups)

  # Full YAML fragments (already indented) injected via ${var}.
  # Leading "\n" exits the template's comment line (see user-data.yaml.tpl) so
  # the injected keys land as real YAML in the rendered snippet.
  ssh_key_fragment = local.ssh_pubkey != "" ? (
    "\n" +
    "    ssh_authorized_keys:\n" +
    "      - ${local.ssh_pubkey}\n"
  ) : ""
  harden_fragment = local.harden ? (
    "write_files:\n" +
    "  - path: /etc/ssh/sshd_config.d/99-security-hardening.conf\n" +
    "    content: |\n" +
    "      PasswordAuthentication no\n" +
    "      PermitRootLogin prohibit-password\n" +
    "runcmd:\n" +
    "  - systemctl restart ssh\n"
  ) : ""
}

resource "proxmox_virtual_environment_file" "user_data" {
  content_type = "snippets"
  datastore_id = var.snippet_datastore_id
  node_name    = var.node_name

  source_raw {
    file_name = "${var.vm_name}-user-data.yaml"
    data = templatefile("${path.module}/user-data.yaml.tpl", {
      vm_name          = var.vm_name
      admin_user       = local.admin_user
      admin_pass       = local.admin_pass
      groups_csv       = local.groups_csv
      ssh_key_fragment = local.ssh_key_fragment
      harden_fragment  = local.harden_fragment
    })
  }
}
