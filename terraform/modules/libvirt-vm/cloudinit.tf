locals {
  network_config = {
    version = 2

    ethernets = {
      for nic in var.vm.interfaces : nic.key => merge(
        {
          match = {
            macaddress = nic.mac
          }

          set-name = nic.name
          dhcp4    = nic.dhcp4
          dhcp6    = nic.dhcp6
        },

        length(nic.addresses) > 0 ? {
          addresses = nic.addresses
        } : {},

        nic.gateway != null ? {
          routes = [
            {
              to  = "default"
              via = nic.gateway
            }
          ]
        } : {},

        length(nic.nameservers) > 0 ? {
          nameservers = {
            addresses = nic.nameservers
          }
        } : {},

        nic.boot_optional ? {
          optional = true
        } : {},

        nic.link_local != null ? {
          link-local = nic.link_local
        } : {}
      )
    }
  }
}

resource "libvirt_cloudinit_disk" "seed" {
  name = "${var.vm.name}-cloudinit"

  meta_data = yamlencode({
    instance-id    = var.vm.name
    local-hostname = var.vm.name
  })

  user_data = "#cloud-config\n${yamlencode({
    hostname         = var.vm.name
    manage_etc_hosts = true
    ssh_pwauth       = false
    disable_root     = true

    users = [
      {
        name        = var.ssh_user
        groups      = ["adm", "sudo"]
        shell       = "/bin/bash"
        lock_passwd = true
        sudo        = "ALL=(ALL) NOPASSWD:ALL"

        ssh_authorized_keys = [
          var.ssh_public_key
        ]
      }
    ]

    package_update = true

    packages = var.packages

    runcmd = [
      ["systemctl", "start", "qemu-guest-agent"]
    ]
  })}"

  network_config = yamlencode(local.network_config)
}
