resource "libvirt_domain" "vm" {
  name        = var.vm.name
  description = var.vm.description

  type        = "kvm"
  running     = var.vm.running
  autostart   = var.vm.autostart
  vcpu        = var.vm.vcpu
  memory      = var.vm.memory_mib
  memory_unit = "MiB"

  cpu = {
    mode = var.vm.cpu_mode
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
    disks = concat(
      [
        {
          driver = {
            name = "qemu"
            type = "qcow2"
          }

          source = {
            file = {
              file = libvirt_volume.root.path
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
              file = libvirt_volume.cloudinit.path
            }
          }

          target = {
            dev = "sda"
            bus = "sata"
          }
        }
      ],
      [
        for dev, volume in libvirt_volume.data : {
          driver = {
            name = "qemu"
            type = "qcow2"
          }

          source = {
            file = {
              file = volume.path
            }
          }

          target = {
            dev = dev
            bus = "virtio"
          }
        }
      ]
    )

    interfaces = [
      for nic in var.vm.interfaces : {
        mac = {
          address = nic.mac
        }

        model = {
          type = "virtio"
        }

        source = {
          network = {
            network = nic.network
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
