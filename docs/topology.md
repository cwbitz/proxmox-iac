# Network Topology

```
                            Internet (ISP)
                                  │
                          PPPoE / DHCP WAN
                                  │
                        ┌─────────▼─────────┐
                        │   OpenWrt Router   │  (out of scope / own project)
                        │   10.0.10.1/24     │
                        └─────────┬─────────┘
                                  │ vmbr0 (VLAN aware)
                         ┌────────▼─────────┐
                         │     pve-node-1   │
                         │     192.0.2.10    │  (managed by this repo)
                         └────────┬─────────┘
                        ┌─────────┼─────────┐
                        │         │         │
                ┌───────▼────┐ ┌──▼───────┐ ┌▼──────────┐
                │truenas-prod│ │router-01 │ │ (future)  │
                │  .21 (201) │ │ .1 (101) │ │ app nodes │
                │ HBA/ZFS    │ │ openwrt  │ │           │
                └────────────┘ └──────────┘ └───────────┘
```

## Design Notes
- Single L3 segment `198.18.10.0/24`; IP ranges allocated by purpose (see docs/ipam.md)
- VLAN reservations: 1=lan (vmbr0 is VLAN aware)
- This repo manages **only** the PVE host (Ansible) + the VMs on it (Terraform).
  OpenWrt, TrueNAS app config, Docker stacks etc. are out of scope / own projects.
- Docker container stack deployment is owned by the external project
  `ansible-docker-stack-deployer`; this repo only delivers clean nodes via
  cloud-init templates + Terraform.