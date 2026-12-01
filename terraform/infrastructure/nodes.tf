locals {
  ssh_public_key = trimspace(
    file(pathexpand(var.ssh_public_key_path))
  )
}

module "nodes" {
  source   = "../modules/libvirt-vm"
  for_each = local.nodes

  vm = merge(each.value, {
    name = each.key
  })

  pool_name       = libvirt_pool.lab.name
  base_image_path = libvirt_volume.base["ubuntu2404"].path

  ssh_user       = var.vm_user
  ssh_public_key = local.ssh_public_key
}
