# Terraform test for the per-node module: pure plan-time checks (mock
# providers, no real PVE). Run: `terraform -chdir=<module> test` (or `tofu` —
# re-run `init` with the SAME tool first: the two share `.terraform/` and each
# only installs its own lock/provider set).

mock_provider "proxmox" {}
mock_provider "external" {}

# The module feeds the VM's `disk.import_from` from the download resource's
# computed `id`, which the provider validates as `<datastore>:iso/<file>`. A
# mock provider hands out an opaque random id, so pin a realistic one here or
# the plan fails on its own fixture (OpenTofu validates it; Terraform happens
# not to, which is why this was invisible on the CI path).
override_resource {
  target = proxmox_download_file.image_import
  values = {
    id = "local:iso/debian-13-generic.qcow2"
  }
}

variables {
  node_hostname   = "pve-test"
  node            = { host = "192.0.2.10", storage = "local-lvm" }
  image_storage   = "local"
  snippet_storage = "local"
  timezone        = "UTC"
  ntp_servers     = []
  vm_mirrors = {
    package         = { apt = "", pacman = "", suse = "", rhel = "", freebsd = "" }
    docker_registry = []
    github          = ""
  }
  ciuser      = "admin"
  cipassword  = "change-me"
  vm_defaults = {}
  images = {
    "debian-13-generic" = {
      os        = "debian"
      method    = "import"
      url       = "https://example.invalid/debian-13-generic.qcow2"
      file_name = "debian-13-generic.qcow2"
    }
  }
  vms = {
    vm1 = {
      vmid  = 100
      node  = "pve-test"
      image = "debian-13-generic"
      tags  = ["role-test", "env-dev"]
    }
  }
}

run "valid_config_plans" {
  command = plan
}

run "rejects_both_image_and_nixos" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid  = 100
        node  = "pve-test"
        image = "debian-13-generic"
        nixos = { packages = [] }
        tags  = ["role-test", "env-dev"]
      }
    }
  }
  expect_failures = [var.vms]
}

run "rejects_static_ip_without_gateway" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid      = 100
        node      = "pve-test"
        image     = "debian-13-generic"
        ipconfig0 = { ip = "192.0.2.21/24" }
        tags      = ["role-test", "env-dev"]
      }
    }
  }
  expect_failures = [var.vms]
}

run "accepts_raw_ipconfig0_dhcp" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid      = 100
        node      = "pve-test"
        image     = "debian-13-generic"
        ipconfig0 = { ip = "dhcp" }
        tags      = ["role-test", "env-dev"]
      }
    }
  }
}

run "accepts_raw_scsi0_and_net0" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid   = 100
        node   = "pve-test"
        image  = "debian-13-generic"
        scsihw = "virtio-scsi-single"
        scsi0 = {
          storage  = "local-lvm"
          size     = 32
          discard  = "on"
          iothread = true
          ssd      = true
        }
        net0 = { model = "virtio", bridge = "vmbr0", tag = 40, mac = "BC:24:11:00:00:01" }
        net1 = { model = "virtio", bridge = "vmbr0", tag = 70 }
        tags = ["role-test", "env-dev"]
      }
    }
  }
}

run "rejects_pve_invalid_tag_characters" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid  = 100
        node  = "pve-test"
        image = "debian-13-generic"
        tags  = ["role:docker", "env-prod"]
      }
    }
  }
  expect_failures = [var.vms]
}

run "rejects_duplicate_tag" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid  = 100
        node  = "pve-test"
        image = "debian-13-generic"
        tags  = ["role-docker", "env-prod", "env-prod"]
      }
    }
  }
  expect_failures = [var.vms]
}

run "accepts_no_tags" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid  = 100
        node  = "pve-test"
        image = "debian-13-generic"
        tags  = []
      }
    }
  }
}

run "accepts_arbitrary_valid_tags" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid  = 100
        node  = "pve-test"
        image = "debian-13-generic"
        tags  = ["team-alpha", "docker", "role-gpu2", "env-prod"]
      }
    }
  }
}

run "accepts_raw_cloud_init_and_backup_keys" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vmid         = 100
        node         = "pve-test"
        image        = "debian-13-generic"
        ipconfig0    = { ip = "192.0.2.21/24", gw = "192.0.2.1" }
        nameserver   = "192.0.2.1"
        searchdomain = "internal"
        ciuser       = "admin"
        cipassword   = "change-me"
        sshkeys      = ""
        onboot       = true
        startup      = "order=10"
        tags         = ["role-test", "env-dev"]
        backup = {
          storage  = "pbs-local"
          schedule = "02:00"
          prune-backups = {
            keep-daily   = 7
            keep-weekly  = 4
            keep-monthly = 3
          }
        }
      }
    }
  }
}

run "accepts_registered_usb_passthrough" {
  command = plan
  variables {
    usb_mappings = {
      "estkme-dot" = {
        node   = "pve-test"
        path   = ""
        device = "0bda:0165"
      }
    }
    vms = {
      vm1 = {
        vmid        = 100
        node        = "pve-test"
        image       = "debian-13-generic"
        tags        = ["role-test", "env-dev"]
        passthrough = [{ name = "estkme-dot", kind = "usb" }]
      }
    }
  }
}

run "skips_absent_usb_passthrough_mapping" {
  command = plan
  variables {
    usb_mappings = {}
    vms = {
      vm1 = {
        vmid        = 100
        node        = "pve-test"
        image       = "debian-13-generic"
        tags        = ["role-test", "env-dev"]
        passthrough = [{ name = "estkme-dot", kind = "usb" }]
      }
    }
  }
}
