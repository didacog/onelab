#
# Disk Pools
#
output "pool_id" {
  description = "Libvirt storage pool UUID"
  value       = libvirt_pool.lab.id
}

output "pool_name" {
  description = "Libvirt storage pool name"
  value       = libvirt_pool.lab.name
}

output "pool_path" {
  description = "Storage directory on the hypervisor"
  value       = var.pool_path
}
#
# Networks
#
output "networks" {
  description = "Provisioned laboratory virtual networks"

  value = {
    for key, network in libvirt_network.lab : key => {
      id     = network.id
      name   = network.name
      bridge = network.bridge.name
      cidr   = var.networks[key].cidr
    }
  }
}
#
# Base Images
#
output "images" {
  description = "Available base operating system images"

  value = {
    for key, image in libvirt_volume.base : key => {
      id   = image.id
      name = image.name
      path = image.path
      pool = image.pool
    }
  }
}
#
# Test VM
#
output "test_vm" {
  description = "Test virtual machine connection details"

  value = {
    id   = libvirt_domain.test.id
    name = libvirt_domain.test.name
    ip   = local.test_vm.ip
    user = var.vm_user
    mac  = local.test_vm.mac
    ssh  = "ssh -J vmhost ${var.vm_user}@${local.test_vm.ip}"
    disk = libvirt_volume.test_root.path
  }
}
