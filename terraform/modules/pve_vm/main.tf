resource "proxmox_virtual_environment_vm" "this" {
  name      = var.vm_name
  node_name = var.node_name
  vm_id     = var.vm_id
  tags      = var.tags
  on_boot   = var.on_boot

  clone {
    vm_id        = var.clone.vm_id
    datastore_id = var.clone.datastore_id
    retries      = var.clone.retries
    full         = true
  }

  cpu {
    cores   = var.cpu.cores
    sockets = var.cpu.sockets
    type    = var.cpu.type
  }

  memory {
    dedicated = var.memory_mb
  }

  disk {
    datastore_id = var.disk.datastore_id
    interface    = "scsi0"
    size         = var.disk.size_gb
    discard      = var.disk.discard
    iothread     = var.disk.iothread
  }

  network_device {
    bridge  = var.network.bridge
    vlan_id = var.network.vlan_id
    model   = var.network.model
  }

  initialization {
    ip_config {
      ipv4 {
        address = var.ip_config.ipv4_address
        gateway = var.ip_config.ipv4_gateway
      }
    }
    dns {
      domain  = var.dns.domain
      servers = var.dns.servers
    }
    user_account {
      username = var.ci_user.username
      keys     = [trimspace(var.ci_user.ssh_public_key)]
    }
  }

  agent {
    enabled = true
  }

  startup {
    order = var.startup_order
  }
}
