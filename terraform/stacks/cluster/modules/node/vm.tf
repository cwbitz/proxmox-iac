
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
  vm_id           = each.value.vmid
  tags            = each.value.tags
  on_boot         = each.value.onboot
  started         = each.value.started != "false"
  bios            = each.value.bios
  machine         = each.value.machine
  scsi_hardware   = each.value.scsihw
  stop_on_destroy = !each.value.agent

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
      # shutdown survives `terraform apply`; host-boot behaviour is `onboot`.
      started,
    ]

    # Recreate the VM when the selected base image changes. disk.import_from /
    # file_id only take effect at creation, so without this an image swap would
    # update in place and leave the OLD OS disk (see vm_image_identity above).
    replace_triggered_by = [terraform_data.vm_image_identity[each.key]]

    # PCI `passthrough` entries must reference a mapping that exists in the table
    # Ansible generated (terraform/passthrough.auto.tfvars.json) ...
    precondition {
      condition = alltrue([
        for p in each.value.passthrough :
        p.kind == "usb" || contains(keys(var.pci_mappings), p.name)
      ])
      error_message = "vms.<name>.passthrough references a PCI mapping name that does not exist in the generated PVE resource-mapping tables. Run `make pve --tags passthrough` (or `--tags terraform_bridge`) to refresh terraform/passthrough.auto.tfvars.json, or fix the name."
    }

    # ... that mapping must belong to THIS VM's node. USB entries are gated on
    # presence in the bridge: a missing mapping is skipped (no `usb` device
    # attached) instead of failing the plan; a retained mapping for an unplugged
    # declared device remains attached for runtime hotplug.
    precondition {
      condition = alltrue([
        for p in each.value.passthrough :
        p.kind == "usb"
        ? (
          !contains(keys(var.usb_mappings), p.name)
          || try(var.usb_mappings[p.name].node, "") == var.node_hostname
        )
        : try(var.pci_mappings[p.name].node, "") == var.node_hostname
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
    type    = each.value.cpu
  }

  memory {
    dedicated = each.value.memory
    # Balloon minimum (raw PVE `balloon`); auto-ballooning uses PVE's default
    # `shares` weight, so a value below dedicated lets pvestatd reclaim memory.
    floating = each.value.balloon
  }

  disk {
    datastore_id = local.vm_storage[each.key]
    # method "import": uncompressed image downloaded as import content.
    import_from = local.vm_image[each.key].method == "import" ? proxmox_download_file.image_import[local.vm_image_key[each.key]].id : null
    # method "iso": prepared/prebuilt disk on an iso-content storage.
    file_id   = local.vm_image[each.key].method == "iso" ? "${var.image_storage}:iso/${local.vm_image[each.key].file_name}" : null
    interface = "scsi0"
    size      = local.vm_disk[each.key].size
    discard   = local.vm_disk[each.key].discard
    iothread  = local.vm_disk[each.key].iothread
    ssd       = local.vm_disk[each.key].ssd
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
  # creation time, so changing `tpmstate0` forces a replacement (documented).
  dynamic "tpm_state" {
    for_each = each.value.tpmstate0 != null ? [1] : []
    content {
      datastore_id = each.value.tpmstate0.storage != "" ? each.value.tpmstate0.storage : local.vm_storage[each.key]
      version      = each.value.tpmstate0.version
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
  # net0 is the primary NIC; net1..net3 are optional extra NICs (raw PVE netN
  # property strings: model/mac + bridge/tag).
  network_device = [
    for nic in [
      each.value.net0 != null ? each.value.net0 : { model = "virtio", bridge = "vmbr0", tag = null, mac = null },
      each.value.net1,
      each.value.net2,
      each.value.net3,
      ] : {
      bridge       = nic.bridge != null ? nic.bridge : "vmbr0"
      vlan_id      = nic.tag
      model        = nic.model != null ? nic.model : "virtio"
      mac_address  = nic.mac
      disconnected = null
      enabled      = null
      firewall     = null
      mtu          = null
      queues       = null
      rate_limit   = null
      trunks       = null
    } if nic != null
  ]

  # No cloud-init at all for os="none" (TrueNAS/OpenWrt): no drive, no user-data.
  dynamic "initialization" {
    for_each = local.vm_os[each.key] == "none" ? [] : [1]
    content {
      # The cloud-init drive must live on a storage that exists on this node
      # (the provider default `local-lvm` is not present on every PVE install).
      datastore_id = local.vm_storage[each.key]
      # FreeBSD gets a v2 network-config; everyone else uses inline ip/dns.
      dynamic "ip_config" {
        for_each = local.vm_os[each.key] == "freebsd" ? [] : [1]
        content {
          ipv4 {
            # Empty static ip (or raw `ip=dhcp`) => DHCP (no static gateway).
            address = local.vm_ipconfig[each.key].ip != "" ? local.vm_ipconfig[each.key].ip : "dhcp"
            gateway = local.vm_ipconfig[each.key].ip != "" ? local.vm_ipconfig[each.key].gw : null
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
      user_data_file_id    = "${var.snippet_storage}:snippets/${each.key}-user-data.yaml"
      network_data_file_id = local.vm_os[each.key] == "freebsd" ? "${var.snippet_storage}:snippets/${each.key}-network-config.yaml" : null
    }
  }

  vga {
    type = local.vm_vga[each.key]
  }

  dynamic "serial_device" {
    for_each = local.vm_serial[each.key] != "" ? [1] : []
    content {
      device = local.vm_serial[each.key]
    }
  }

  dynamic "audio_device" {
    for_each = local.vm_vga[each.key] == "qxl" ? [1] : []
    content {
      device  = "ich9-intel-hda"
      driver  = "spice"
      enabled = true
    }
  }

  agent {
    enabled = each.value.agent
  }

  startup {
    order = tonumber(split("=", each.value.startup)[1])
  }
}
