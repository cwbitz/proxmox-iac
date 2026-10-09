# Resources for one PVE node. The provider is injected by the root stack
# (terraform/stacks/cluster/providers.tf, one endpoint per unit); the stack
# instantiates this module once per node via `for_each = var.nodes`.
#
# VMs are created straight from the base image catalog (`var.images`): a
# download/import for uncompressed qcow2 images, or an iso-storage `file_id`
# import for archives that are prepared on the host (or prebuilt, e.g. NixOS).
# There is NO PVE template and NO clone. All first-boot customization lives in
# the cloud-init user-data rendered per OS family.
#
# Split by concern: locals.tf / data.tf / images.tf / cloud_init.tf / vm.tf /
# backup.tf.
