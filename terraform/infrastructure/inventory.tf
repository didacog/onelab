locals {
  inventory_roles = toset([
    for spec in values(local.lab_node_specs) :
    spec.role
  ])

  inventory_hosts = {
    for name, spec in local.lab_node_specs : name => {
      ansible_host = split("/", one([
        for nic in module.nodes[name].vm.interfaces :
        nic.addresses[0]
        if nic.key == "mgmt"
      ]))[0]

      lab_role = spec.role

      lab_interfaces = {
        for nic in module.nodes[name].vm.interfaces :
        nic.key => {
          name      = nic.name
          mac       = nic.mac
          addresses = nic.addresses
          network   = nic.network
        }
      }

      lab_data_disks = {
        for dev, disk in module.nodes[name].vm.data_disks :
        dev => {
          device       = "/dev/${dev}"
          capacity_gib = disk.capacity_gib
        }
      }
    }
  }

  ansible_inventory = {
    all = {
      vars = {
        ansible_user               = var.vm_user
        ansible_ssh_common_args    = "-o ProxyJump=${var.ssh_jump}"
        ansible_python_interpreter = "/usr/bin/python3"
      }

      children = {
        for role in local.inventory_roles : role => {
          hosts = {
            for name, host in local.inventory_hosts :
            name => host
            if host.lab_role == role
          }
        }
      }
    }
  }
}

output "ansible_inventory" {
  description = "Generated Ansible inventory in YAML format"
  value       = yamlencode(local.ansible_inventory)
}
