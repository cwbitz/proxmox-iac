#cloud-config
hostname: ${vm_name}
users:
  - name: ${admin_user}
    groups: ${groups_csv}
    shell: /bin/bash
    sudo: ALL=(ALL) ALL
    lock_passwd: false
    passwd: ${admin_pass}
${ssh_key_fragment}${harden_fragment}