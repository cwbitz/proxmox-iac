
# --- Cloud-init snippets ------------------------------------------------------

resource "proxmox_virtual_environment_file" "user_data" {
  for_each = { for name, vm in var.vms : name => vm if local.vm_os[name] != "none" }

  content_type = "snippets"
  datastore_id = var.snippet_storage
  node_name    = var.node_hostname

  source_raw {
    file_name = "${each.key}-user-data.yaml"
    data      = local.user_data[each.key]
  }

  depends_on = [terraform_data.image_precheck]
}

# FreeBSD 15.1 uses nuageinit, which only understands cloud-init network-config
# v2 (`ethernets`); PVE emits v1, which makes nuageinit crash and skip
# timezone/write_files/runcmd. Supply a v2 config per FreeBSD VM.
resource "proxmox_virtual_environment_file" "freebsd_network" {
  for_each = { for name, vm in var.vms : name => vm if local.vm_os[name] == "freebsd" }

  content_type = "snippets"
  datastore_id = var.snippet_storage
  node_name    = var.node_hostname

  depends_on = [terraform_data.image_precheck]

  source_raw {
    file_name = "${each.key}-network-config.yaml"
    data = yamlencode({
      version = 2
      ethernets = {
        vtnet0 = {
          dhcp4     = local.vm_ipconfig[each.key].ip == ""
          addresses = local.vm_ipconfig[each.key].ip != "" ? [local.vm_ipconfig[each.key].ip] : []
          gateway4  = local.vm_ipconfig[each.key].gw
          nameservers = {
            addresses = local.vm_dns[each.key].servers
            search    = [local.vm_dns[each.key].domain]
          }
        }
      }
    })
  }
}
