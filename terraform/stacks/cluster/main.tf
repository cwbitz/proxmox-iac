# Shared cluster stack: one module instance per node of THIS unit.
#
# A unit has exactly one PVE endpoint, so all of its nodes share the single
# provider configured in providers.tf. The per-node data (`var.nodes`) and the
# unit's `var.vms` come from the generated *.auto.tfvars in the unit directory.
#
# All VM / snippet / backup resources live in ./modules/node.

module "node" {
  for_each = var.nodes
  source   = "./modules/node"

  node_hostname = each.key
  node          = each.value
  vms           = { for name, vm in var.vms : name => vm if vm.node_name == each.key }

  images               = var.vm_images
  image_storage_id     = var.image_storage_id
  vm_image_mirror_root = var.vm_image_mirror_root
  snippet_storage_id   = var.snippet_storage_id
  admin_user           = var.admin_user
  admin_password       = var.admin_password
  admin_uid            = var.admin_uid
  admin_gid            = var.admin_gid
  root_password        = var.root_password
  vm_defaults          = var.vm_defaults
  vm_tag_prefixes      = var.vm_tag_prefixes
  vm_backup_defaults   = var.vm_backup_defaults
  timezone             = var.timezone
  ntp_servers          = var.ntp_servers
  mirror_sites         = var.mirror_sites
  vm_mirrors           = var.vm_mirrors
  pci_mappings         = var.pci_mappings
  usb_mappings         = var.usb_mappings
}
