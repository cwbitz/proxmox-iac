# Terraform test for the per-node module: pure plan-time checks (mock
# providers, no real PVE). Run: `terraform -chdir=<module> test`.

mock_provider "proxmox" {}
mock_provider "external" {}

variables {
  node_hostname      = "pve-test"
  node               = { host = "192.0.2.10", storage_id = "local-lvm" }
  image_storage_id   = "local"
  snippet_storage_id = "local"
  ssh_user           = "terraform"
  timezone           = "UTC"
  ntp_servers        = []
  mirror_sites       = {}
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
      }
    }
  }
  expect_failures = [var.vms]
}
