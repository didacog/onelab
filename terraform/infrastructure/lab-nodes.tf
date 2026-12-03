locals {
  lab_node_specs = {
    one-fe01 = {
      description = "OpenNebula frontend"
      role        = "frontend"
      host_id     = 10
      vcpu        = 4
      memory_mib  = 16384
      disk_gib    = 100
      networks    = ["mgmt", "storage"]
      data_disks  = {}
    }

    one-kvm01 = {
      description = "OpenNebula KVM compute node 01"
      role        = "kvm"
      host_id     = 21
      vcpu        = 4
      memory_mib  = 12288
      disk_gib    = 80
      networks    = ["mgmt", "storage", "workload"]
      data_disks  = {}
    }

    one-kvm02 = {
      description = "OpenNebula KVM compute node 02"
      role        = "kvm"
      host_id     = 22
      vcpu        = 4
      memory_mib  = 12288
      disk_gib    = 80
      networks    = ["mgmt", "storage", "workload"]
      data_disks  = {}
    }

    one-storage01 = {
      description = "OpenNebula shared storage node"
      role        = "storage"
      host_id     = 30
      vcpu        = 2
      memory_mib  = 4096
      disk_gib    = 20
      networks    = ["mgmt", "storage"]

      data_disks = {
        vdb = {
          capacity_gib = 200
        }
      }
    }

    one-ops01 = {
      description = "Monitoring and operations node"
      role        = "ops"
      host_id     = 40
      vcpu        = 2
      memory_mib  = 4096
      disk_gib    = 40
      networks    = ["mgmt"]
      data_disks  = {}
    }
  }
}

locals {
  nic_profiles = {
    mgmt = {
      name   = "mgmt0"
      mac_id = "00"
    }

    storage = {
      name   = "storage0"
      mac_id = "01"
    }

    workload = {
      name   = "workload0"
      mac_id = "02"
    }
  }

  lab_nodes = {
    for name, spec in local.lab_node_specs : name => {
      description      = spec.description
      vcpu             = spec.vcpu
      memory_mib       = spec.memory_mib
      disk_gib         = spec.disk_gib
      data_disks       = spec.data_disks
      pci_host_devices = lookup(var.pci_host_devices, name, [])

      cpu_mode  = "host-passthrough"
      running   = true
      autostart = false

      interfaces = [
        for net in spec.networks : {
          key     = net
          name    = local.nic_profiles[net].name
          network = libvirt_network.lab[net].name

          mac = format(
            "52:54:00:15:%s:%02d",
            local.nic_profiles[net].mac_id,
            spec.host_id
          )

          dhcp4 = false
          dhcp6 = false

          addresses = net != "workload" ? [
            format(
              "%s/%s",
              cidrhost(var.networks[net].cidr, spec.host_id),
              split("/", var.networks[net].cidr)[1]
            )
          ] : []

          gateway = net == "mgmt" ? cidrhost(
            var.networks["mgmt"].cidr, 1
          ) : null

          nameservers = net == "mgmt" ? [
            cidrhost(var.networks["mgmt"].cidr, 1)
          ] : []

          boot_optional = net == "workload"
          link_local    = net == "workload" ? [] : null
        }
      ]
    }
  }

  nodes = local.lab_nodes

}
