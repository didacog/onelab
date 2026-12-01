output "vm" {
  description = "Provisioned virtual machine information"

  value = {
    id         = libvirt_domain.vm.id
    uuid       = libvirt_domain.vm.uuid
    name       = libvirt_domain.vm.name
    disk       = libvirt_volume.root.path
    cloudinit  = libvirt_volume.cloudinit.path
    vcpu       = var.vm.vcpu
    memory_mib = var.vm.memory_mib
    disk_gib   = var.vm.disk_gib
    interfaces = var.vm.interfaces
    data_disks = {
      for dev, volume in libvirt_volume.data : dev => {
        path         = volume.path
        capacity_gib = var.vm.data_disks[dev].capacity_gib
      }
    }
  }
}
