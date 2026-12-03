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
    hostdevs = length(var.vm.pci_host_devices) > 0 ? [
      for pci in var.vm.pci_host_devices : {
        managed = false

        # Compute-only passthrough: disable firmware option ROMs.
        rom = {
          enabled = "no"
        }

        subsys_pci = {
          driver = { name = "vfio" }
          source = {
            address = {
              domain   = parseint(substr(pci, 0, 4), 16)
              bus      = parseint(substr(pci, 5, 2), 16)
              slot     = parseint(substr(pci, 8, 2), 16)
              function = parseint(substr(pci, 11, 1), 16)
            }
          }
        }
      }
    ] : null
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
