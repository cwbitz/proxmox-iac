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
  node_hostname      = "pve-test"
  node               = { host = "192.0.2.10", storage_id = "local-lvm" }
  image_storage_id   = "local"
  snippet_storage_id = "local"
  timezone           = "UTC"
  ntp_servers        = []
  vm_mirrors = {
    package         = { apt = "", pacman = "", suse = "", rhel = "", freebsd = "" }
    docker_registry = []
    github          = ""
  }
  admin_user     = "admin"
  admin_password = "change-me"
  vm_defaults    = {}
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
      vm_id     = 100
      node_name = "pve-test"
      image     = "debian-13-generic"
      tags      = ["role-test", "env-dev"]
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
        vm_id     = 100
        node_name = "pve-test"
        image     = "debian-13-generic"
        nixos     = { packages = [] }
        tags      = ["role-test", "env-dev"]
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
        vm_id     = 100
        node_name = "pve-test"
        image     = "debian-13-generic"
        ip_cidr   = "192.0.2.21/24"
        tags      = ["role-test", "env-dev"]
      }
    }
  }
  expect_failures = [var.vms]
}

run "rejects_pve_invalid_tag_characters" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vm_id     = 100
        node_name = "pve-test"
        image     = "debian-13-generic"
        tags      = ["role:docker", "env-prod"]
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
        vm_id     = 100
        node_name = "pve-test"
        image     = "debian-13-generic"
        tags      = ["role-docker", "env-prod", "env-prod"]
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
        vm_id     = 100
        node_name = "pve-test"
        image     = "debian-13-generic"
        tags      = []
      }
    }
  }
}

run "accepts_arbitrary_valid_tags" {
  command = plan
  variables {
    vms = {
      vm1 = {
        vm_id     = 100
        node_name = "pve-test"
        image     = "debian-13-generic"
        tags      = ["team-alpha", "docker", "role-gpu2", "env-prod"]
      }
    }
  }
}
