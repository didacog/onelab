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
