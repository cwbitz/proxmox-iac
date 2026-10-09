
# --- Password hashing (snippet stores only the SHA-512 crypt hash) ------------
# Runs on the control node (needs python3 + openssl). The per-VM salt is derived
# from the VM name, so the hash is stable across plans.
data "external" "admin_password" {
  # for_each keys must not derive from sensitive values, so key on the VM map
  for_each = var.vms

  program = ["python3", "${path.module}/scripts/hash_password.py"]
  query = {
    password = local.vm_admin[each.key].admin_password
    salt     = substr(sha256(each.key), 0, 16)
  }
}

data "external" "root_password" {
  for_each = var.vms

  program = ["python3", "${path.module}/scripts/hash_password.py"]
  query = {
    password = local.vm_root[each.key].root_password
    salt     = substr(sha256(each.key), 0, 16)
  }
}
