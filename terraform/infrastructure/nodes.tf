locals {
  ssh_public_key = trimspace(
    file(pathexpand(var.ssh_public_key_path))
  )

  test_nodes = {
    "one-test01" = {
      description = "OpenNebula laboratory qualification VM"
      vcpu        = 2
      memory_mib  = 2048
      disk_gib    = 20
      cpu_mode    = "host-passthrough"

      interfaces = [
        {
          key     = "mgmt"
          name    = "mgmt0"
          network = libvirt_network.lab["mgmt"].name
          mac     = "52:54:00:15:00:50"
          dhcp4   = false
          dhcp6   = false

          addresses = [
            "${cidrhost(var.networks["mgmt"].cidr, 50)}/${split("/", var.networks["mgmt"].cidr)[1]}"
          ]

          gateway = cidrhost(
            var.networks["mgmt"].cidr, 1
          )

          nameservers = [
            cidrhost(var.networks["mgmt"].cidr, 1)
          ]
        }
      ]
    }
  }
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
