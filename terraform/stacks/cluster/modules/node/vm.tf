
# --- Per-VM VM resource -------------------------------------------------------

# Image-identity trigger: the VM disk is populated via disk.import_from /
# file_id, which are applied ONLY at creation time. Changing vms.<name>.image
# (or the per-VM `nixos` image) therefore would NOT recreate the VM on its own —
# Terraform would update in place and keep the OLD OS disk. This per-VM
# terraform_data encodes the resolved image key so the VM can force a
# replacement when it changes (see `replace_triggered_by` in the VM lifecycle).
resource "terraform_data" "vm_image_identity" {
  for_each = var.vms
  triggers_replace = {
    image = local.vm_image_key[each.key]
  }
}

resource "proxmox_virtual_environment_vm" "this" {
  for_each = var.vms

  depends_on = [
    terraform_data.image_precheck,
    terraform_data.image_prepare,
    proxmox_virtual_environment_file.user_data,
    proxmox_virtual_environment_file.freebsd_network,
  ]

  name            = each.key
  node_name       = var.node_hostname
  vm_id           = each.value.vm_id
  tags            = each.value.tags
  on_boot         = each.value.on_boot
  started         = each.value.started != "false"
  bios            = each.value.bios
  machine         = each.value.machine_type
  scsi_hardware   = each.value.scsihw
  stop_on_destroy = !each.value.agent_enabled

  # `ignore_changes` must be a STATIC list (Terraform rejects conditionals here),
  # so it is applied to every VM — but it only has an effect for WINDOWS guests:
  # PVE pins their machine type to a versioned string (pc-q35-<ver>+pveN) and
  # PERSISTS it in the VM config, so the read-back value differs from our
  # requested "q35" (perpetual in-place diff otherwise). Linux/other guests keep
  # "q35" (their runtime "+pveN" resolution is NOT stored), so this is a no-op
  # for them and does not mask real machine drift.
  # See docs/runbooks.md -> "Terraform state & drift".
  lifecycle {
    ignore_changes = [
      machine,
      # Power state is operator-owned: `started` only selects the state at
      # creation. Later applies never start/stop the VM, so a manual start or
      # shutdown survives `terraform apply`; host-boot behaviour is `on_boot`.
      started,
    ]

    # Recreate the VM when the selected base image changes. disk.import_from /
    # file_id only take effect at creation, so without this an image swap would
    # update in place and leave the OLD OS disk (see vm_image_identity above).
    replace_triggered_by = [terraform_data.vm_image_identity[each.key]]

    # `passthrough` entries must reference a mapping that exists in the table
    # Ansible generated (terraform/passthrough.auto.tfvars.json) ...
    precondition {
      condition = alltrue([
        for p in each.value.passthrough :
        p.kind == "usb"
        ? contains(keys(var.usb_mappings), p.name)
        : contains(keys(var.pci_mappings), p.name)
      ])
      error_message = "vms.<name>.passthrough references a mapping name that does not exist in the generated PVE resource-mapping tables. Run `make pve --tags passthrough` (or `--tags terraform_bridge`) to refresh terraform/passthrough.auto.tfvars.json, or fix the name."
    }

    # ... and that mapping must belong to THIS VM's node.
    precondition {
      condition = alltrue([
        for p in each.value.passthrough :
        (p.kind == "usb"
          ? try(var.usb_mappings[p.name].node, "")
        : try(var.pci_mappings[p.name].node, "")) == var.node_hostname
      ])
      error_message = "vms.<name>.passthrough references a PVE resource mapping that belongs to a DIFFERENT node than the VM. Place the VM on that node or choose a mapping registered on this node."
    }
  }

  operating_system {
    type = local.vm_ostype[each.key]
  }

  cpu {
    cores   = each.value.cores
    sockets = 1
    type    = each.value.cpu_type
  }

  memory {
    dedicated = each.value.memory_mb
    # Balloon minimum (PVE `balloon`); auto-ballooning uses PVE's default
    # `shares` weight, so a value below dedicated lets pvestatd reclaim memory.
    floating = each.value.memory_floating_mb
  }

  disk {
    datastore_id = local.vm_storage[each.key]
    # method "import": uncompressed image downloaded as import content.
    import_from = local.vm_image[each.key].method == "import" ? proxmox_download_file.image_import[local.vm_image_key[each.key]].id : null
    # method "iso": prepared/prebuilt disk on an iso-content storage.
    file_id   = local.vm_image[each.key].method == "iso" ? "${var.image_storage_id}:iso/${local.vm_image[each.key].file_name}" : null
    interface = "scsi0"
    size      = each.value.disk_size_gb
    discard   = each.value.disk_discard ? "on" : "off"
    iothread  = each.value.disk_iothread
    ssd       = each.value.disk_ssd
  }

  # UEFI firmware ("ovmf") needs an EFI vars disk; created automatically.
  # `pre_enrolled_keys` enables Secure Boot, driven by the opt-in per-VM
  # `secure_boot` knob (OFF unless explicitly set), so unsigned UEFI bootloaders
  # (TrueNAS, openwrt, ...) are not rejected by the firmware.
  dynamic "efi_disk" {
    for_each = each.value.bios == "ovmf" ? [1] : []
    content {
      datastore_id      = local.vm_storage[each.key]
      file_format       = "raw"
      type              = "4m"
      pre_enrolled_keys = local.vm_secure_boot[each.key]
    }
  }

  # Optional TPM 2.0 state device (Windows 11). Version can only be set at
  # creation time, so changing `tpm` forces a replacement (documented).
  dynamic "tpm_state" {
    for_each = each.value.tpm ? [1] : []
    content {
      datastore_id = local.vm_storage[each.key]
      version      = "v2.0"
    }
  }

  # PCI(e) passthrough: raw `hostpci` entries + name-resolved `passthrough`
  # entries (kind="pci"), both collapsed into hostpci0..N. The host must already
  # bind each device to vfio-pci (pve role passthrough slice).
  dynamic "hostpci" {
    for_each = local.vm_hostpci[each.key]
    content {
      device  = hostpci.value.device
      id      = hostpci.value.id
      mapping = hostpci.value.mapping
      pcie    = hostpci.value.pcie
      xvga    = hostpci.value.xvga
      rombar  = hostpci.value.rombar
    }
  }

  # USB passthrough by mapping name (kind="usb").
  dynamic "usb" {
    for_each = local.vm_usb[each.key]
    content {
      mapping = usb.value.mapping
      usb3    = usb.value.usb3
    }
  }

  # The provider exposes network_device as a list attribute (not a block).
  # net0 is the primary NIC; extra_nics add tagged/trunk legs.
  network_device = concat(
    [{
      bridge       = each.value.bridge
      vlan_id      = each.value.vlan_id
      model        = each.value.nic_model
      mac_address  = null
      disconnected = null
      enabled      = null
      firewall     = null
      mtu          = null
      queues       = null
      rate_limit   = null
      trunks       = null
    }],
    [
      for n in each.value.extra_nics : {
        bridge       = n.bridge
        vlan_id      = n.vlan_id
        model        = n.model
        mac_address  = n.mac
        disconnected = null
        enabled      = null
        firewall     = null
        mtu          = null
        queues       = null
        rate_limit   = null
        trunks       = null
      }
    ]
  )

  # No cloud-init at all for os="none" (TrueNAS/OpenWrt): no drive, no user-data.
  dynamic "initialization" {
    for_each = local.vm_os[each.key] == "none" ? [] : [1]
    content {
      # FreeBSD gets a v2 network-config; everyone else uses inline ip/dns.
      dynamic "ip_config" {
        for_each = local.vm_os[each.key] == "freebsd" ? [] : [1]
        content {
          ipv4 {
            # Empty ip_cidr => DHCP (no static gateway).
            address = each.value.ip_cidr != "" ? each.value.ip_cidr : "dhcp"
            gateway = each.value.ip_cidr != "" ? each.value.gateway : null
          }
        }
      }
      dynamic "dns" {
        for_each = local.vm_os[each.key] == "freebsd" ? [] : [1]
        content {
          domain  = local.vm_dns[each.key].domain
          servers = local.vm_dns[each.key].servers
        }
      }
      user_data_file_id    = "${var.snippet_storage_id}:snippets/${each.key}-user-data.yaml"
      network_data_file_id = local.vm_os[each.key] == "freebsd" ? "${var.snippet_storage_id}:snippets/${each.key}-network-config.yaml" : null
    }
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
