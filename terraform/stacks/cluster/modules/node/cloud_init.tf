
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
