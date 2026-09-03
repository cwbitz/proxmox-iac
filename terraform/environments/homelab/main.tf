# Day 0-1: create VMs from Cloud-Init template
module "vms" {
  source   = "../../modules/pve_vm"
  for_each = var.vms

  vm_name   = each.key
  vm_id     = each.value.vm_id
  node_name = each.value.node_name

  clone     = var.clone_template
  cpu       = { cores = each.value.cores }
  memory_mb = each.value.memory_mb

  disk = {
    datastore_id = each.value.disk_datastore_id
    size_gb      = each.value.disk_size_gb
  }

  network = {
    bridge  = each.value.bridge
    vlan_id = each.value.vlan_id
  }

  ip_config = {
    ipv4_address = each.value.ip_cidr
    ipv4_gateway = each.value.gateway
  }

  dns = var.dns
  ci_user = {
    username       = var.ci_username
    ssh_public_key = var.ci_ssh_public_key
  }

  tags          = concat(["vm_baseline"], each.value.tags)
  on_boot       = each.value.on_boot
  startup_order = each.value.startup_order
}

# --- State handoff: Terraform -> Ansible -------------------------------
# Deterministic static inventory rendered from IPAM variables.
# (Alternative: community.general.proxmox dynamic inventory + constructed
#  groups — see docs/runbooks.md for the trade-off discussion.)

locals {
  pve_hosts = var.pve_hosts
  vms = {
    for name, vm in var.vms : name => merge(vm, {
      ip = split("/", vm.ip_cidr)[0]
    })
  }
  roles = distinct([for _, vm in var.vms : vm.role])
  groups = {
    for role in local.roles : role => [
      for name, vm in var.vms : name if vm.role == role
    ]
  }
}

resource "local_file" "ansible_inventory" {
  content = templatefile("${path.module}/inventory.tmpl", {
    pve_hosts   = local.pve_hosts
    vms         = local.vms
    groups      = local.groups
    ci_username = var.ci_username
  })
  # NOTE: assumes Terraform is run from the repo root (Makefile) or via -chdir from repo root
  filename             = abspath("${path.root}/../../../ansible/inventory/hosts.ini")
  file_permission      = "0644"
  directory_permission = "0755"
}

# --- Day 2: PBS storage registration (declarative) ------------------------
# Registers each configured PBS repository as PVE storage (the Ansible
# pbs/backup slices create the datastore + pbs-backup@pbs user on the PBS
# side; this resource wires that repository into PVE).

resource "proxmox_storage_pbs" "this" {
  for_each = { for e in var.pbs_storage_entries : e.id => e }

  id          = each.value.id
  server      = each.value.server
  datastore   = each.value.datastore
  username    = each.value.username
  password    = each.value.password
  fingerprint = each.value.fingerprint
  content     = ["backup"]
}
