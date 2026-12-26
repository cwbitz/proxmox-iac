# Changelog

## [0.4.1](https://github.com/cwbitz/proxmox-iac/compare/v0.4.0...v0.4.1) (2026-12-26)


### Bug Fixes

* **bootstrap:** add admin as the last SSH bootstrap identity ([#27](https://github.com/cwbitz/proxmox-iac/issues/27)) ([8358175](https://github.com/cwbitz/proxmox-iac/commit/83581757f3cd7ff33d6a13e28b287ad65203af53))

## [0.4.0](https://github.com/cwbitz/proxmox-iac/compare/v0.3.0...v0.4.0) (2026-12-25)


### Features

* add vault policy tooling, PAM convergence, and CPU/region runtime support ([#23](https://github.com/cwbitz/proxmox-iac/issues/23)) ([c7b0a32](https://github.com/cwbitz/proxmox-iac/commit/c7b0a32e2106f89596dc476704669e0bc188bbc5))

## [0.3.0](https://github.com/cwbitz/proxmox-iac/compare/v0.2.0...v0.3.0) (2026-12-23)


### ⚠ BREAKING CHANGES

* **config:** rename guest honk enable switch
* **users:** migrate shared OS users role to optional admin username
* **pve:** organize host configuration under PVE domains
* **terraform:** restructure VM defaults, guest users and PBS backup policy

### Features

* **make:** support VM selection on configure and rename create to fleet ([b23da36](https://github.com/cwbitz/proxmox-iac/commit/b23da3668f3b0accb10111342b4cd2dfa03f79b6))
* **terraform:** restructure VM defaults, guest users and PBS backup policy ([b534140](https://github.com/cwbitz/proxmox-iac/commit/b5341405918b925b240ca21e657b19aee0987816))
* **users:** migrate shared OS users role to optional admin username ([a8c436a](https://github.com/cwbitz/proxmox-iac/commit/a8c436a97924af75904e3ca991d18af33b2580d0))


### Code Refactoring

* **config:** rename guest honk enable switch ([21310a4](https://github.com/cwbitz/proxmox-iac/commit/21310a43c7bac5b54d008acef89dbeb969316251))
* **pve:** organize host configuration under PVE domains ([ed5acfa](https://github.com/cwbitz/proxmox-iac/commit/ed5acfa9f204c8c6f02b30f5be7e4e883c065b67))

## [0.2.0](https://github.com/cwbitz/proxmox-iac/compare/v0.1.0...v0.2.0) (2026-12-23)


### ⚠ BREAKING CHANGES

* **vault:** rename user password keys to vault_user_*
* **make:** replace REBUILD with FORCE
* **host:** nest user identity settings and rename gui to webgui
* **host:** unify the account model around a users mapping
* **host:** drive the sshd policy from explicit knobs
* **vm:** VMs no longer get a container engine from cloud-init; the OpenWrt builder VMs must have Docker and its Python SDK installed manually before building.
* **guest:** vms.<name>.nixos.docker is removed and the default guest package lists no longer install Docker or podman; operators must add their container engine explicitly.
* **vm:** the samba module no longer installs or starts winbind; AD-integrated guests must manage winbind explicitly.
* **vm:** guest files must list the new modules and move the old flat knobs under their module mapping (for example zfs_datasets -> zfs.datasets, samba_users -> samba.users, zfs_exporter_listen -> exporters.zfs_listen, extra_nics -> network.extra_nics).
* **ansible:** package_mirror is removed; set mirrors.apt to the Debian suite root (or leave it empty for official sources).
* **ansible:** host_vars/<host>/main.yml must use ssh_keys.<id>.{pubkey,privkey}, admin_username and create_admin_user instead of host_*_ssh_*key_file, host_admin_username and create_admin_account.
* **ansible:** move the PCIe MSR knob into pcie_passthrough
* **ansible:** nest the package mirror host knobs
* **ansible:** nest the sshd host knobs
* **make:** replace ANSIBLE_ARGS with HOST/TAGS/SKIP_TAGS
* **ansible:** nest the IOMMU host knobs
* **ansible:** nest the PCIe passthrough host knobs
* **ansible:** nest the PBS datastore host knobs
* **ansible:** nest the nut host knobs
* **terraform:** the `vm_tag_prefixes` variable is gone; remove it from tfvars. Tags are validated for format only.
* **terraform:** the `mirror_sites` variable is gone; existing tfvars must delete the table and set `vm_mirrors.package.<manager>` to a base URL.
* **make:** rename the operator variables
* **ansible:** split PVE bootstrap from the site play
* align host knob and node_exporter naming
* **terraform:** the `ssh_user` Terraform variable is removed from the stack and the node module; the provider SSH username is now the fixed `terraform` account.
* **make:** the `HOST_KEY=1` flag on `make deploy` and `make host-bootstrap` is renamed to `REFRESH=1`; `HOST_KEY` is no longer read.
* **inventory:** `ansible/inventory/hosts.yml` must nest the PVE hosts under `all_clusters` > `pve_cluster_<N>`, and the previous group-wide knobs move either to `host_vars/<host>/main.yml` (per host) or to `group_vars/pve_cluster_<N>/main.yml` (per cluster). Secrets live only in the per-host `host_vars/<host>/vault.yml`.
* **storage:** `vm_images["truenas-scale"]` is removed, so a `vms.<name>.image = "truenas-scale"` entry no longer resolves.
* **terraform:** the Terraform state layout and resource addresses change (module.node_<alias> -> module.node["<node>"]; state under envs/<unit>/). An existing state needs a one-time 'terragrunt state mv' per node; see docs/runbooks.md -> Terraform layout migration.
* **pve:** host_admin_user and the flat host_{admin,root,ansible}_ssh_pubkey_file knobs are replaced by host_ssh_identities and host_admin_enabled in host_vars/<host>/main.yml; existing per-host files must be migrated (see inventory/host_vars/example/main.yml).
* **terraform:** the old flat mirror variables are removed; migrate tfvars to the new mirror_sites / vm_mirrors schema.
* **make:** flatten command names and default to OpenTofu
* **nixos:** `vms.<name>.image` is now optional; each VM must set exactly one of `image` / `nixos`. The NixOS builder runs in an LXC on the PVE host (flake_ref only supplies the flake attribute selector).
* **users:** existing PVE host users move to uid:gid 5000:5000 (admin), 6000:6000 (ansible), 6001:6001 (terraform); existing VM admin users are re-created at 5000:5000 on the next rebuild.
* **vm:** `vms.<name>.user_data_extra` (string, cloud-init doc) is replaced by `vms.<name>.extra_runcmd` (list of shell commands) and `vms.<name>.gpu` is removed; the vault password file moved from ~/.config/projects/<project>/vault_password to .../ansible_vault_password.
* **vm:** Terraform variables admin_pass/root_pass (and their per-VM overrides / vm_defaults references) are now admin_password/root_password; the vault keys host_admin_pass/host_ansible_pass/vault_host_root_pass/ vault_pbs_backup_pass/vault_nut_admin_pass/vault_nut_slave_pass are now *_password; and the operator vault password file moved to ~/.config/projects/<project>/vault_password. Update external tfvars, scripts and the on-disk vault keys accordingly (this commit migrates the local keys).
* **vm:** `vms.<name>.template` is replaced by `vms.<name>.image`, and `make ans-templates` / PVE templates are no longer used. Existing VMs must be recreated from the image catalog.
* `make tf-lock` is renamed to `make tf-lock-restore` (no alias), and the PBS host var `pbs_datastore_device_uuid` is replaced by `pbs_datastore_device_id` (a /dev/disk/by-id name).

### Features

* agent-only SSH, per-host probe, root keys and VM user parity ([c689d09](https://github.com/cwbitz/proxmox-iac/commit/c689d09333e1533a3561aec5f5fe6df95603d8b2))
* **ansible:** add an optional VM runtime layer ([798dc19](https://github.com/cwbitz/proxmox-iac/commit/798dc198ff480d2f24b4c36f141274236bd5b5f0))
* **ansible:** add PVE online upgrade (dist-upgrade + kernel reboot) ([76d870c](https://github.com/cwbitz/proxmox-iac/commit/76d870ca2a88dfdce4509265c20bd0835b72b6ab))
* **ansible:** add the NVIDIA GPU guest module ([4225d78](https://github.com/cwbitz/proxmox-iac/commit/4225d78f1666171e98ed95ea022235adf0087418))
* **ansible:** converge storage packages and Houston UI ([b81b61f](https://github.com/cwbitz/proxmox-iac/commit/b81b61f8c2fb52adb9664a98e44c8fcc70dce670))
* **ansible:** converge the smartctl textfile collector ([79d0f13](https://github.com/cwbitz/proxmox-iac/commit/79d0f1358a90229b12820079b3287c099e578cf5))
* **ansible:** converge the storage guest network and base state ([1940507](https://github.com/cwbitz/proxmox-iac/commit/1940507aee7b9bb9ef6466011758f21baec76223))
* **ansible:** converge the ZFS exporter ([bc95b73](https://github.com/cwbitz/proxmox-iac/commit/bc95b7302927d75a3b65a9cdd2ff0e9549a3cade))
* **ansible:** Debian apt mirror slice (TUNA/USTC/custom) ([d5addac](https://github.com/cwbitz/proxmox-iac/commit/d5addac93ab614ff9291c656d5ebdfea5f49d0fb))
* **ansible:** install a read-only PVE API exporter ([8f1649a](https://github.com/cwbitz/proxmox-iac/commit/8f1649a318c35a83af4b5c2136bb0654def48428))
* **backup:** PBS storage registration + backup jobs; unify Tofu-&gt;Terraform ([245ecf8](https://github.com/cwbitz/proxmox-iac/commit/245ecf88d32c1bcf64ad54880948dca08e2202a8))
* **backup:** per-VM backup jobs, Ansible PBS storage, hypervisor extension, automation paths ([95f5cca](https://github.com/cwbitz/proxmox-iac/commit/95f5ccac4bcf1b8843966abc8afea028b259c441))
* **host:** add Web GUI defaults knob ([e9f1dde](https://github.com/cwbitz/proxmox-iac/commit/e9f1dde461c74525cbd87398725cd799adc6d303))
* **host:** drive the sshd policy from explicit knobs ([bcf5a7c](https://github.com/cwbitz/proxmox-iac/commit/bcf5a7cbbf1b5ce2f2ff187f65b0cc43c3ed82b8))
* **hostkeys:** scope the known_hosts refresh to HOST ([95a8325](https://github.com/cwbitz/proxmox-iac/commit/95a8325cfeab7550d32124f746f247224778a0d4))
* **host:** manage /etc/network/interfaces with a dead-man switch ([f96c04d](https://github.com/cwbitz/proxmox-iac/commit/f96c04d49a56f1075148e2c112a33fcb60da9ba0))
* **host:** nest user identity settings and rename gui to webgui ([270c6fc](https://github.com/cwbitz/proxmox-iac/commit/270c6fcfce9cb3e08b428bfb5f48852a2bde0255))
* **host:** retire disabled monitoring and NUT slices ([1e5618f](https://github.com/cwbitz/proxmox-iac/commit/1e5618f5f5f701772213bd41c468c60c1b9a860b))
* **host:** unify the account model around a users mapping ([1aacb30](https://github.com/cwbitz/proxmox-iac/commit/1aacb30d2ca49ef89620b562d2ceaff184bf1cee))
* **inventory:** add dynamic Ansible inventory script ([d492c13](https://github.com/cwbitz/proxmox-iac/commit/d492c13f85cb5967e24f7a0f24ce153ddcd2720b))
* **inventory:** generate guest inventory from vm_inventory output ([a344693](https://github.com/cwbitz/proxmox-iac/commit/a3446934781a85f56a362681027b5a719b61215c))
* **inventory:** per-cluster units with a group/host variable split ([3daf6b4](https://github.com/cwbitz/proxmox-iac/commit/3daf6b42006b2c926bfb909a876d3c0c8ce3e651))
* Keychain 3 ssh-agent, release-please, and stable PBS device locator ([9b2d001](https://github.com/cwbitz/proxmox-iac/commit/9b2d0014f005e98814a3f1cf525ab54875070e92))
* **lint:** reject real identifiers in tracked files ([d4f4078](https://github.com/cwbitz/proxmox-iac/commit/d4f4078c628f5c4c5ef7d63aeec58c06d686b9c3))
* **lint:** validate operator knobs from a committed schema ([43a99e2](https://github.com/cwbitz/proxmox-iac/commit/43a99e249fe8edc5eeeaabfed76a20ef72b7bd7a))
* **lint:** verify helper scripts are executable ([c35d550](https://github.com/cwbitz/proxmox-iac/commit/c35d550da8a159a94443d60bd417f0fd1ca0de7c))
* **make:** add a rebuilt-host reset switch ([85e347a](https://github.com/cwbitz/proxmox-iac/commit/85e347a7fc4b3df6c0370bb9045b5c0a0ca4a4f7))
* **make:** add SSH host-key refresh for rebuilt hosts ([d1429c0](https://github.com/cwbitz/proxmox-iac/commit/d1429c09ab8dcf596af9f69b9568ecad38797bad))
* **make:** prune the pve exporter token on REBUILD=1 ([a52f3c0](https://github.com/cwbitz/proxmox-iac/commit/a52f3c05a4a55127f9567be71fd6ce3e8e014c71))
* **make:** re-sort vault keys alphabetically after vault-edit ([33f83bd](https://github.com/cwbitz/proxmox-iac/commit/33f83bd8268f24e42edabdffd9a9ddad8ca4caba))
* **make:** reject unsupported command-line variables ([0e5dcdf](https://github.com/cwbitz/proxmox-iac/commit/0e5dcdfa34a5f88e71af911627a1022fa90326ef))
* **make:** report the top-level key count after vault-edit ([cb1c073](https://github.com/cwbitz/proxmox-iac/commit/cb1c0730c2011f3e8ef6f387037d01ebf943d58e))
* **make:** skip test hosts in deploy and resolve host selection ([28e3802](https://github.com/cwbitz/proxmox-iac/commit/28e3802209d553ec5faa7350e51f970cca48d1e8))
* **monitoring:** enable the node_exporter collectors the dashboards read ([df235f9](https://github.com/cwbitz/proxmox-iac/commit/df235f9e1dc0076a15392cd0def781e2b6078ce3))
* **nixos:** auto-select the builder VMID in 8000-8999 ([c3ad351](https://github.com/cwbitz/proxmox-iac/commit/c3ad3510bef896f8d5905b5e75fd24fe492ba2dd))
* **nixos:** declarative system.autoUpgrade + node-exporter textfile via bridge ([35f18db](https://github.com/cwbitz/proxmox-iac/commit/35f18db636255f883fa1323aac7720571b444e58))
* **nixos:** per-VM NixOS images via a first-class nixos field + builder LXC ([51dcb92](https://github.com/cwbitz/proxmox-iac/commit/51dcb92cd4bd6353c3a057bd449495f7e4d67817))
* **passthrough:** support USB resource mappings end to end ([dfc2332](https://github.com/cwbitz/proxmox-iac/commit/dfc2332cbcb4b11b5e6e3523305aed8918a004e1))
* **pbs:** schedule datastore GC and snapshot verification ([a94d12e](https://github.com/cwbitz/proxmox-iac/commit/a94d12efc80c013f2e20aeb81a043d48cda64bf4))
* **pve:** auto-register local PBS datastore as PVE storage ([7f376ac](https://github.com/cwbitz/proxmox-iac/commit/7f376acc507f8e11b435b1e91ade26bd38f398d5))
* **pve:** bundle a minimal NixOS template flake; pin explicit template flavors ([e25cd0e](https://github.com/cwbitz/proxmox-iac/commit/e25cd0ecebcebd43c623135a20041edb1e891972))
* **pve:** fixed explicit UIDs for standard users (admin=1000, ansible=1001, terraform=1002) ([711f04a](https://github.com/cwbitz/proxmox-iac/commit/711f04ad5f2f5abb76390473e74f81e532528acf))
* **pve:** load SSH keys from explicit vault private-key paths ([b9c45fd](https://github.com/cwbitz/proxmox-iac/commit/b9c45fd41544f18168f35a3b58dcf401e18cfa73))
* **pve:** model PVE host users as host_ssh_identities ([eb86b83](https://github.com/cwbitz/proxmox-iac/commit/eb86b83235e3b86d083449176f0a814533710c9e))
* **pve:** operator-tunable tag style ([00f41fa](https://github.com/cwbitz/proxmox-iac/commit/00f41fa082a33f8b30762e7b12ef0e557f3397b8))
* **pve:** RBAC, VLAN-aware networking, passthrough, old-kernel cleanup ([c097d69](https://github.com/cwbitz/proxmox-iac/commit/c097d698a1a6c2534bb3e6992b408d88ccac308b))
* **pve:** restrict automation-account SSH access ([999a1a0](https://github.com/cwbitz/proxmox-iac/commit/999a1a0259d9d927fa8f5e8b3e05b67b55956146))
* **pve:** support ZFS-backed PBS datastore via pbs_datastore_fs ([c5bad75](https://github.com/cwbitz/proxmox-iac/commit/c5bad7510c839229184981b131501e259c806367))
* **pve:** unified package mirror + FreeBSD/NixOS template support ([0689c97](https://github.com/cwbitz/proxmox-iac/commit/0689c9777f1ef2715afad38bab9dd5d3f5805a3d))
* **pve:** validate template host arch against per-OS presets ([0ea6326](https://github.com/cwbitz/proxmox-iac/commit/0ea63269f022d9771806e290f4836cd3f3f8eb7e))
* **templates:** configurable VM console (xterm.js / noVNC / SPICE) ([35102fb](https://github.com/cwbitz/proxmox-iac/commit/35102fb0c44a1c7ac308b1ea9d0aaca73f9303f5))
* **templates:** serial + VGA consoles, NixOS cloud-init and guest agent ([10fcacc](https://github.com/cwbitz/proxmox-iac/commit/10fcacccc87ae05940349087762f02f6cdd59bf8))
* **terraform:** add an ignored VM power state ([f24f8f7](https://github.com/cwbitz/proxmox-iac/commit/f24f8f7e834131dce7fda1417ab294b6139f4793))
* **terraform:** add per-VM guest swap knob (swap_size_gb) ([3415aea](https://github.com/cwbitz/proxmox-iac/commit/3415aea4e2d3a437b213e58b8b63eebc1978c23c))
* **terraform:** add ubuntu-24.04 and rocky-9 cloud images ([6f265d8](https://github.com/cwbitz/proxmox-iac/commit/6f265d8e80c798e0b96b83fde1879a3ee0694350))
* **terraform:** group guest mirrors into vm_mirrors + mirror_sites ([df1450d](https://github.com/cwbitz/proxmox-iac/commit/df1450d789dc0b92fe657eb743b2af96e1927099))
* **terraform:** pin the node_exporter listen address to the VM static IP ([1c4584d](https://github.com/cwbitz/proxmox-iac/commit/1c4584dba488aa2c35f230e2c65168d8a241891f))
* **terraform:** provision the iac automation account via cloud-init ([677d29a](https://github.com/cwbitz/proxmox-iac/commit/677d29ab3619f2d2aaafe628e6725a85dce837ee))
* **terraform:** support extra NICs per VM ([b7b0cb5](https://github.com/cwbitz/proxmox-iac/commit/b7b0cb5c20477ef07521324fb01b8939ea0e04f8))
* **terraform:** typed guest tags with an opt-in namespace ([731f028](https://github.com/cwbitz/proxmox-iac/commit/731f028f84fe31cb7c31702adb28d735dc6b48d2))
* **terraform:** verify image checksums with sha256 or sha512 ([3a02fc5](https://github.com/cwbitz/proxmox-iac/commit/3a02fc5f8340767610b93687d4bcf00245992171))
* **tf:** configurable admin shell in cloud-init user-data ([b6f28f0](https://github.com/cwbitz/proxmox-iac/commit/b6f28f01af8631a0ca8fb7a0e6c7fba93f785a62))
* **tf:** OpenTofu state encryption, optional S3 backend and openbao option ([e53a937](https://github.com/cwbitz/proxmox-iac/commit/e53a937d97813cb04ecf65efa3c351ee56772491))
* **users:** adopt fixed UID:GID allocation scheme on host and VMs ([100b968](https://github.com/cwbitz/proxmox-iac/commit/100b9688de009457bea7b0c259faf3a7f8e11d52))
* **vault:** add ansible-vault for OpenWrt credentials ([3db8784](https://github.com/cwbitz/proxmox-iac/commit/3db87843096190a2ffc147fe35d3bc9508c306dc))
* **vault:** add rotate target for generated secrets ([38f4ba2](https://github.com/cwbitz/proxmox-iac/commit/38f4ba24ad554a85b6fb3d05d02fd879e5d34c82))
* **vm:** add egress SNAT for honk ([1f413b2](https://github.com/cwbitz/proxmox-iac/commit/1f413b2a4732dd25c75009d3b5a0fdfe211f34bd))
* **vm:** add the honk guest module ([5179446](https://github.com/cwbitz/proxmox-iac/commit/51794467ead95e1301244541e5b5c9a31b8ee6b5))
* **vm:** download the honk geodata assets ([c595ef9](https://github.com/cwbitz/proxmox-iac/commit/c595ef979f335fe737f6ea9c2f464143f7b8f012))
* **vm:** generate the honk UI secret automatically ([829fe3a](https://github.com/cwbitz/proxmox-iac/commit/829fe3a2d5c1f9c0d8b5616d047bafa805bd1ed7))
* **vm:** global mirror overrides, single-document extra_runcmd, user-maintained GPU drivers ([87cab72](https://github.com/cwbitz/proxmox-iac/commit/87cab7227ad8dec314bd35e3491f7cda299b861b))
* **vm:** hash cloud-init passwords and add per-OS vms examples ([3bc62f4](https://github.com/cwbitz/proxmox-iac/commit/3bc62f452a62f28b9580e3d740b26588a2c068a1))
* **vm:** install prometheus-node-exporter in every cloud-init VM ([6b28909](https://github.com/cwbitz/proxmox-iac/commit/6b289096842b1ad1018de8b28f3c5ba46811f8ec))
* **vm:** install the compose/build CLI with each family's container engine ([f56682d](https://github.com/cwbitz/proxmox-iac/commit/f56682d9d25f40d5f75fd9ef1b83a9ffbe81e5c1))
* **vm:** leave container-engine installation to the operator ([b10483c](https://github.com/cwbitz/proxmox-iac/commit/b10483c8e4cc9d1356fe9339d4cab1bb39e798ac))
* **vm:** manage the sshd policy on Debian guests ([9c8244b](https://github.com/cwbitz/proxmox-iac/commit/9c8244b466e278c4ce6a10ba1b068c6eda138d3a))
* **vm:** passthrough mapping bridge, host timezone, and first-boot packages ([4f98f47](https://github.com/cwbitz/proxmox-iac/commit/4f98f475643d5bfb9bd15223bb8a09b2080fa206))
* **vm:** per-instance user_data_extra and password variable rename ([8c98994](https://github.com/cwbitz/proxmox-iac/commit/8c989948486d50d9224f809e638819574e9f2019))
* **vm:** per-VM guest OS upgrade policy + node-exporter upgrade metrics ([72e72c5](https://github.com/cwbitz/proxmox-iac/commit/72e72c56290be90e3ea4774539cbd5c8364a6aee))
* **vm:** register the NVIDIA docker runtime durably ([25264ac](https://github.com/cwbitz/proxmox-iac/commit/25264acbb09e4db94029a5c1aad571ea64d69ccb))
* **vm:** route honk through a dedicated egress interface ([a3f7bdb](https://github.com/cwbitz/proxmox-iac/commit/a3f7bdb631f91ada37584c8cceb53c3ec531e202))
* **vm:** support non-cloud-init images and gate prebuilt images ([6478786](https://github.com/cwbitz/proxmox-iac/commit/6478786424d72b62fb4c3bb79c3e5c805d8b820a))
* **windows:** scaffold cloudbase-init golden-image flow ([49800d0](https://github.com/cwbitz/proxmox-iac/commit/49800d0e788cc648762273b001da5247ac701483))


### Bug Fixes

* address the ponytail review findings ([f9c8f40](https://github.com/cwbitz/proxmox-iac/commit/f9c8f409a9f9eaecc7b447279d3d8b5233a5ebb0))
* **ansible:** skip NetworkManager config when it is absent ([f6a1c81](https://github.com/cwbitz/proxmox-iac/commit/f6a1c81680892207da2910911a561a2f6160e4fc))
* **bootstrap:** prefer iac credentials and use host role ([81e5241](https://github.com/cwbitz/proxmox-iac/commit/81e52417756c30a88086daefeaf9abaf879e2109))
* **docs:** keep generated module provider versions independent of ignored lockfiles ([#14](https://github.com/cwbitz/proxmox-iac/issues/14)) ([0181931](https://github.com/cwbitz/proxmox-iac/commit/018193122ee2f5cb567d0a990f9e1d2ec560fb31))
* **freebsd:** start sshd and set root password on first boot ([7076f1c](https://github.com/cwbitz/proxmox-iac/commit/7076f1c97583473d3574fbeea742983cc3ae1fc7))
* **helpers:** keep control-node tasks unprivileged under become ([73e1020](https://github.com/cwbitz/proxmox-iac/commit/73e10208b5396b77176086afc165734d71b15a7f))
* **host:** harden the network guard and support addressed bridges ([bb533d0](https://github.com/cwbitz/proxmox-iac/commit/bb533d03123744d7e3aca80476cefc1d839dba75))
* **hostkeys:** verify SSH host keys and refresh them atomically ([d32b662](https://github.com/cwbitz/proxmox-iac/commit/d32b66210e9987b95b3215dc89c4ba0af98c24b0))
* **host:** make day-0 slices convergent and dry-run safe ([#1](https://github.com/cwbitz/proxmox-iac/issues/1)) ([fdcd7d5](https://github.com/cwbitz/proxmox-iac/commit/fdcd7d588deac655b07f5ca8f368f8634262db01))
* **inventory:** fail on unparsable dynamic inventory source ([f44558f](https://github.com/cwbitz/proxmox-iac/commit/f44558f911fdec6e5de55391d3e0458a3497006e))
* **lint:** silence run-once false positive and editor schema fetch ([310221f](https://github.com/cwbitz/proxmox-iac/commit/310221faeaf419527b9b0d672a073d344fcafac9))
* **lint:** skip host-value validation without an inventory ([ac2ecb5](https://github.com/cwbitz/proxmox-iac/commit/ac2ecb524d20ae9e02809a7a3b3a6e1d33176743))
* **make:** resolve the REBUILD host from the deployable selection ([77bd088](https://github.com/cwbitz/proxmox-iac/commit/77bd088e0559706bf0ecfea5c58d34e2581155bf))
* **make:** retry ssh-keyscan and filter host keys ([36472c9](https://github.com/cwbitz/proxmox-iac/commit/36472c9ae01cba2d9dc84d22b22ddfb1c74e4301))
* **make:** run guest configure through the shared ssh-agent wrapper ([#12](https://github.com/cwbitz/proxmox-iac/issues/12)) ([1f9fe7e](https://github.com/cwbitz/proxmox-iac/commit/1f9fe7edf4b754e633497b76ea04ad12343d5e35))
* **make:** strip blank lines from the scaffolded vault ([5421081](https://github.com/cwbitz/proxmox-iac/commit/5421081b7d8a6ca6f1ab552e67fe331b602fb709))
* **make:** use TF_BACKEND for the provider lock and the state key guard ([6261d63](https://github.com/cwbitz/proxmox-iac/commit/6261d63ea7b871c0df4931930d2560595bcda874))
* **nixos:** .img images, control-node bridge check, cloud-init networking ([f08aad6](https://github.com/cwbitz/proxmox-iac/commit/f08aad635709ee1a72c535fa13adee8cd49a2658))
* **nixos:** auto-select the builder VMID in 80000-89999 ([2f35d89](https://github.com/cwbitz/proxmox-iac/commit/2f35d89eceb1e08a47b962e25c18a93c6cbf4bed))
* **nixos:** use complete Nix binary caches ([025ab75](https://github.com/cwbitz/proxmox-iac/commit/025ab75ced013696b0afcb496f168a4de2888784))
* **nixos:** wait for the builder network and make it disposable by default ([37aa608](https://github.com/cwbitz/proxmox-iac/commit/37aa6085d0dc9f17b131bb0a564f33a0676031e7))
* **nut:** restart the driver after refreshing USB udev permissions ([#3](https://github.com/cwbitz/proxmox-iac/issues/3)) ([0429a84](https://github.com/cwbitz/proxmox-iac/commit/0429a847c9aaca233185e8b315b6eef8cbc908b1))
* **pbs:** grant backup@pbs DatastorePowerUser so backup prune succeeds ([66bbb1c](https://github.com/cwbitz/proxmox-iac/commit/66bbb1ce87e5bb4a08b5ad8e372252e0baf216a6))
* **pbs:** reuse an existing datastore and skip absent service units ([#4](https://github.com/cwbitz/proxmox-iac/issues/4)) ([206d76a](https://github.com/cwbitz/proxmox-iac/commit/206d76a4801253b7757a86471a0924500fa38dd0))
* **pve:** converge PCI resource mappings on iommugroup drift ([2268710](https://github.com/cwbitz/proxmox-iac/commit/2268710fb8f260dfbaec50a0f773d822d8add9e6))
* **pve:** make Fedora template build number configurable ([b39908e](https://github.com/cwbitz/proxmox-iac/commit/b39908e511557ee8759ce90978dd86c26c20a94e))
* **pve:** port the host role to Ansible core 2.19, PVE 9 and PBS 4 ([80e897e](https://github.com/cwbitz/proxmox-iac/commit/80e897e4a90155f66328518bc73b42fdfda5d8c2))
* **pve:** run passthrough shell tasks under bash ([d78da78](https://github.com/cwbitz/proxmox-iac/commit/d78da78298d6d5110ca67b453cbdaf0f8d2206b5))
* **scripts:** reject vault backups in the privacy check ([b7749f9](https://github.com/cwbitz/proxmox-iac/commit/b7749f9652a85b0e67f7f3539462935b5483b36a))
* **scripts:** restore audit_example_knobs executable mode ([235088e](https://github.com/cwbitz/proxmox-iac/commit/235088eb5c97d1d29b6b1018749c5c251e36e0bf))
* **scripts:** skip guest-layer roles in the host example audit ([77b1604](https://github.com/cwbitz/proxmox-iac/commit/77b1604bac0e6d52c2327ec511d2870e9368d1d5))
* **scripts:** stream command output while it runs ([6dec5d7](https://github.com/cwbitz/proxmox-iac/commit/6dec5d77323b1154a0475eb55d6ad1c7e2f23701))
* **secrets:** treat YAML null as missing in operator knobs ([1114d90](https://github.com/cwbitz/proxmox-iac/commit/1114d90d17183f4843e5943c57deb00f616e8255))
* **ssh-agent:** gate the stdin key-loading fallback ([26785a6](https://github.com/cwbitz/proxmox-iac/commit/26785a69d9a728a3b49f61bc71b861b36ff959e7))
* **ssh:** prefer explicit identity files and disable PTY allocation ([#2](https://github.com/cwbitz/proxmox-iac/issues/2)) ([b5f655c](https://github.com/cwbitz/proxmox-iac/commit/b5f655c0dec004c7c43991dbc94844c1d126ad04))
* **templates:** build cloud-init templates across Debian/RHEL/SUSE/Arch/Kali ([bbbf1d7](https://github.com/cwbitz/proxmox-iac/commit/bbbf1d7dc324bfd9327cb6d2df1b144b59a18ccd))
* **templates:** make image caching idempotent; support FreeBSD via skip_customize ([12f856c](https://github.com/cwbitz/proxmox-iac/commit/12f856c325027a862cd35ec7b568a72284151aa1))
* **terraform:** keep official Debian mirrors without a mirror override ([2998e30](https://github.com/cwbitz/proxmox-iac/commit/2998e308123c199f7699cd0964c0f0839be66093))
* **terraform:** make bootstrap apt installs noninteractive and guard node_exporter config ([#9](https://github.com/cwbitz/proxmox-iac/issues/9)) ([547d085](https://github.com/cwbitz/proxmox-iac/commit/547d0853da04561e8cb85bb08cf0b3a49f144fbb))
* **terraform:** pin immutable dated cloud image URLs ([44e7fd1](https://github.com/cwbitz/proxmox-iac/commit/44e7fd1d9d97b1ab6c502eecb12b59cda7abd336))
* **terraform:** place cloud-init drive on VM storage and precheck snippets ([#8](https://github.com/cwbitz/proxmox-iac/issues/8)) ([cd5c77b](https://github.com/cwbitz/proxmox-iac/commit/cd5c77b5e30475d07de49b7d8b36e4275467bb36))
* **terraform:** recreate a VM when its base image changes ([fb2bd87](https://github.com/cwbitz/proxmox-iac/commit/fb2bd87da479a3cabae97c97827c53ed33c59bd4))
* **terraform:** set network_device as a list attribute ([1e21757](https://github.com/cwbitz/proxmox-iac/commit/1e2175799e3bf1606d2a3ad9cba39893af5294bc))
* **terraform:** test ip_cidr/gateway directly in the network validation ([439e6f2](https://github.com/cwbitz/proxmox-iac/commit/439e6f21fb45b69199c1a878eca0d51df007b8be))
* **terraform:** use official FreeBSD VM image source ([fac8ac4](https://github.com/cwbitz/proxmox-iac/commit/fac8ac41535d20641d29f4202ff1a7f3f8e53d30))
* **terraform:** use the non-deprecated proxmox_download_file resource ([a394158](https://github.com/cwbitz/proxmox-iac/commit/a39415827f5308d85cafda65d208f48c20bb70a8))
* **tf:** pass the PVE node SSH address to the bpg provider and fix precheck ([b0d9269](https://github.com/cwbitz/proxmox-iac/commit/b0d9269e04c5bfd2cdf1b59c3f29fa3c62216c90))
* **tofu:** use valid UUID format for API token placeholder in tfvars example ([f8142b9](https://github.com/cwbitz/proxmox-iac/commit/f8142b9f45706578ec78685b0676c18d8fc4949d))
* **usb-passthrough:** retain mappings for hotplug and reject ambiguous devices ([#5](https://github.com/cwbitz/proxmox-iac/issues/5)) ([b82180a](https://github.com/cwbitz/proxmox-iac/commit/b82180aa61bcec533657cfe95263c7c5c6b6c0bd))
* **vault:** refuse a vault edit that would drop newly written secrets ([be80b1a](https://github.com/cwbitz/proxmox-iac/commit/be80b1a6b51e28dac2751606fbbb04c0b87554f8))
* **vault:** resolve host_vars paths from playbook_dir ([b5e3b87](https://github.com/cwbitz/proxmox-iac/commit/b5e3b87744341d0e5bc60ae7602bd36bc9b3956f))
* **vm:** converge guest modules and support explicit download mirrors ([#6](https://github.com/cwbitz/proxmox-iac/issues/6)) ([30f2979](https://github.com/cwbitz/proxmox-iac/commit/30f2979e119b429f3de1d759ef64bd272be73d76))
* **vm:** ignore PVE-normalized OVMF machine type ([8cff4af](https://github.com/cwbitz/proxmox-iac/commit/8cff4af69b402a7a4da50297a0a5d7d611480104))
* **vm:** install matching kernel headers for GPU and ZFS guests ([#7](https://github.com/cwbitz/proxmox-iac/issues/7)) ([8346c3b](https://github.com/cwbitz/proxmox-iac/commit/8346c3bb536e6affae52b5531adbd04b47a250ad))
* **vm:** isolate first-boot runcmd steps and avoid the cloud-final deadlock ([3c7ab2e](https://github.com/cwbitz/proxmox-iac/commit/3c7ab2e97f743ac0540f1365eeae159958067df1))
* **vm:** prepare images on-host and delete the downloaded archive ([9f9ee86](https://github.com/cwbitz/proxmox-iac/commit/9f9ee86bc1f23d84f5e50e925418d9b7e28ed69a))
* **vm:** remove stale id from extra_nics example ([91bb032](https://github.com/cwbitz/proxmox-iac/commit/91bb0324a698c7f01bb067bd264c41a39b6f6354))
* **vm:** require both ip_cidr and gateway, or neither ([dfcb42a](https://github.com/cwbitz/proxmox-iac/commit/dfcb42a1a07a5bef666a204e29221a6d95e41522))
* **vm:** restart zfs_exporter when its binary or unit changes ([d0b9d43](https://github.com/cwbitz/proxmox-iac/commit/d0b9d4346f58bf855fe7e5e1861b112c278c64b2))
* **vm:** stop cloud-init re-running on every boot ([8e2b987](https://github.com/cwbitz/proxmox-iac/commit/8e2b987fcbcbcb26e499c71565e8041572cdda17))
* **vm:** write node-exporter textfile args to the distro EnvironmentFile ([558f132](https://github.com/cwbitz/proxmox-iac/commit/558f1322375b4b50eb075fa06371d859910a5fdb))


### Code Refactoring

* align host knob and node_exporter naming ([5d78a2d](https://github.com/cwbitz/proxmox-iac/commit/5d78a2d48f8fa0d6b0678fe07400a315dea4c166))
* **ansible:** consolidate host identity and scope settings ([d5ddfe8](https://github.com/cwbitz/proxmox-iac/commit/d5ddfe8816e3c8cbd65414d8ae040aba43649285))
* **ansible:** move the PCIe MSR knob into pcie_passthrough ([4deb540](https://github.com/cwbitz/proxmox-iac/commit/4deb54007f4b829f024a61962fbff835a6d7a841))
* **ansible:** nest the IOMMU host knobs ([83f64a9](https://github.com/cwbitz/proxmox-iac/commit/83f64a93c2e18a0d6b8864dfa7ee4a7af5907ec6))
* **ansible:** nest the nut host knobs ([6af74a0](https://github.com/cwbitz/proxmox-iac/commit/6af74a0f8285763ab8af09496151ccadf46ebc0c))
* **ansible:** nest the package mirror host knobs ([c222a29](https://github.com/cwbitz/proxmox-iac/commit/c222a29ae4453717277aa6baf85fcd175b5c3784))
* **ansible:** nest the PBS datastore host knobs ([2e806d7](https://github.com/cwbitz/proxmox-iac/commit/2e806d7b140580e1c2b519ec2d43243348c482b2))
* **ansible:** nest the PCIe passthrough host knobs ([8df9ce4](https://github.com/cwbitz/proxmox-iac/commit/8df9ce4d6bfab7a838bbac4b2c867056fe906cbe))
* **ansible:** nest the sshd host knobs ([657dc40](https://github.com/cwbitz/proxmox-iac/commit/657dc403167f88ab842b94fef7604aa5e6376dae))
* **ansible:** replace package_mirror with mirrors.apt ([bc61ebd](https://github.com/cwbitz/proxmox-iac/commit/bc61ebd189c6bf75da4300f9bc1764c16ef03e14))
* **ansible:** split PVE bootstrap from the site play ([650192f](https://github.com/cwbitz/proxmox-iac/commit/650192fc95b170e56dc254589be5807d231c735d))
* **guest:** leave container engines to the operator ([5a78987](https://github.com/cwbitz/proxmox-iac/commit/5a789871dde6749d689bbc507e90a006824bb1d1))
* **make:** flatten command names and default to OpenTofu ([2863ca2](https://github.com/cwbitz/proxmox-iac/commit/2863ca279656539b8da7446f8fe5f8e2588a68d8))
* **make:** rename HOST_KEY to REFRESH and promote hostkey-init ([efcce89](https://github.com/cwbitz/proxmox-iac/commit/efcce89dbaff8cd362ba481ac135c3e4a89305be))
* **make:** rename the operator variables ([44b3b10](https://github.com/cwbitz/proxmox-iac/commit/44b3b10accabcd495b5b9087d0898a39a4468755))
* **make:** replace ANSIBLE_ARGS with HOST/TAGS/SKIP_TAGS ([a0d1b08](https://github.com/cwbitz/proxmox-iac/commit/a0d1b08db5c501e70c5033629d19d4bb8a8cc8f2))
* **make:** replace REBUILD with FORCE ([8881671](https://github.com/cwbitz/proxmox-iac/commit/8881671ae31e97c0cb3368e98369ff94cc824f5e))
* **storage:** drop the TrueNAS option for the Debian storage VM ([39dd5e0](https://github.com/cwbitz/proxmox-iac/commit/39dd5e06c9acda5e7fc767a55c866da51b45a5fa))
* **terraform:** adopt env-per-unit layout driven by Terragrunt ([9f4e77a](https://github.com/cwbitz/proxmox-iac/commit/9f4e77ac469cba310e033ce76c04e2fc0ff14fdf))
* **terraform:** hardcode the node SSH user as 'terraform' ([080b3a6](https://github.com/cwbitz/proxmox-iac/commit/080b3a69fc6ca6a6d3d8e7e2aca6f6b15c74dcc5))
* **terraform:** take guest mirror URLs directly ([a49f820](https://github.com/cwbitz/proxmox-iac/commit/a49f8209bcfc2720fd530d6046af9360db5a5b5a))
* **terraform:** validate guest tag format only ([d70c6ee](https://github.com/cwbitz/proxmox-iac/commit/d70c6ee8f38d2e7986cf79ed14b90199ee8ab7b9))
* **vault:** rename user password keys to vault_user_* ([085e8f7](https://github.com/cwbitz/proxmox-iac/commit/085e8f72900afb6431f42dc5a49030b55370851c))
* **vm:** import cloud images directly instead of Ansible templates ([66690f2](https://github.com/cwbitz/proxmox-iac/commit/66690f22e1abb1cc904a556d8d558747adbd18e2))
* **vm:** split the guest layer into composable OS-aware modules ([9571c52](https://github.com/cwbitz/proxmox-iac/commit/9571c52e175aa19adbed1791459f9648dd14307c))
* **vm:** stop managing winbind in the samba module ([f77fa75](https://github.com/cwbitz/proxmox-iac/commit/f77fa752d10b739a6bfc61db615d12c2d539c1f3))

## Changelog

All notable changes to this project are documented in this file. It is managed
by [release-please](https://github.com/googleapis/release-please): version bumps
and entries arrive through a release PR, which is merged only after the required
CI checks pass. Do not edit this file by hand.

The first release is bootstrapped as **v0.1.0** (via `initial-version` in
`release-please-config.json` + the empty `.release-please-manifest.json`); its
entry is generated from the Conventional Commits history when the first release
PR is opened.
