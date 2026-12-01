#
# VM Config
#
locals {
  test_vm = {
    name       = "one-test01"
    vcpu       = 2
    memory_mib = 2048
    disk_gib   = 20
    mac        = "52:54:00:15:00:50"
    ip         = cidrhost(var.networks["mgmt"].cidr, 50)
    prefix     = tonumber(split("/", var.networks["mgmt"].cidr)[1])
    gateway    = cidrhost(var.networks["mgmt"].cidr, 1)
  }
}

resource "libvirt_volume" "test_root" {
  name       = "${local.test_vm.name}.qcow2"
  pool       = libvirt_pool.lab.name
  capacity   = local.test_vm.disk_gib * 1024 * 1024 * 1024
  allocation = 0

  target = {
    format = {
      type = "qcow2"
    }
  }

  backing_store = {
    path = libvirt_volume.base["ubuntu2404"].path

    format = {
      type = "qcow2"
    }
  }
}
#
# Cloud-init Config
#
resource "libvirt_cloudinit_disk" "test" {
  name = "${local.test_vm.name}-cloudinit"

  meta_data = yamlencode({
    instance-id    = local.test_vm.name
    local-hostname = local.test_vm.name
  })

  user_data = "#cloud-config\n${yamlencode({
    hostname         = local.test_vm.name
    manage_etc_hosts = true
    ssh_pwauth       = false
    disable_root     = true

    users = [
      {
        name        = var.vm_user
        groups      = ["adm", "sudo"]
        shell       = "/bin/bash"
        lock_passwd = true
        sudo        = "ALL=(ALL) NOPASSWD:ALL"

        ssh_authorized_keys = [
          trimspace(file(pathexpand(var.ssh_public_key_path)))
        ]
      }
    ]

    package_update = true

    packages = [
      "qemu-guest-agent"
    ]

    runcmd = [
      ["systemctl", "start", "qemu-guest-agent"]
    ]
  })}"

  network_config = yamlencode({
    version = 2

    ethernets = {
      mgmt = {
        match = {
          macaddress = local.test_vm.mac
        }

        set-name = "mgmt0"
        dhcp4    = false
        dhcp6    = false

        addresses = [
          "${local.test_vm.ip}/${local.test_vm.prefix}"
        ]

        routes = [
          {
            to  = "default"
            via = local.test_vm.gateway
          }
        ]

        nameservers = {
          addresses = [local.test_vm.gateway]
        }
      }
    }
  })
}

resource "libvirt_volume" "test_cloudinit" {
  name = "${local.test_vm.name}-cloudinit.iso"
  pool = libvirt_pool.lab.name

  target = {
    format = {
      type = "iso"
    }
  }

  create = {
    content = {
      url = libvirt_cloudinit_disk.test.path
    }
  }
}
#
# Domain Config
#
resource "libvirt_domain" "test" {
  name        = local.test_vm.name
  description = "OpenNebula laboratory qualification VM"

  type        = "kvm"
  running     = true
  vcpu        = local.test_vm.vcpu
  memory      = local.test_vm.memory_mib
  memory_unit = "MiB"

  cpu = {
    mode = "host-passthrough"
  }

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"

    boot_devices = [
      {
        dev = "hd"
      }
    ]
  }

  features = {
    acpi = true
    apic = {}
  }

  devices = {
    disks = [
      {
        driver = {
          name = "qemu"
          type = "qcow2"
        }

        source = {
          file = {
            file = libvirt_volume.test_root.path
          }
        }

        target = {
          dev = "vda"
          bus = "virtio"
        }
      },
      {
        device    = "cdrom"
        read_only = true

        driver = {
          name = "qemu"
          type = "raw"
        }

        source = {
          file = {
            file = libvirt_volume.test_cloudinit.path
          }
        }

        target = {
          dev = "sda"
          bus = "sata"
        }
      }
    ]

    interfaces = [
      {
        mac = {
          address = local.test_vm.mac
        }

        model = {
          type = "virtio"
        }

        source = {
          network = {
            network = libvirt_network.lab["mgmt"].name
          }
        }
      }
    ]

    channels = [
      {
        source = {
          unix = {
            mode = "bind"
          }
        }

        target = {
          virt_io = {
            name = "org.qemu.guest_agent.0"
          }
        }
      }
    ]
  }
}
