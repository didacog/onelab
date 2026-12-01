resource "libvirt_volume" "root" {
  name       = "${var.vm.name}.qcow2"
  pool       = var.pool_name
  capacity   = var.vm.disk_gib * 1024 * 1024 * 1024
  allocation = 0

  target = {
    format = {
      type = "qcow2"
    }
  }

  backing_store = {
    path = var.base_image_path

    format = {
      type = "qcow2"
    }
  }
}

resource "libvirt_volume" "cloudinit" {
  name = "${var.vm.name}-cloudinit.iso"
  pool = var.pool_name

  target = {
    format = {
      type = "iso"
    }
  }

  create = {
    content = {
      url = libvirt_cloudinit_disk.seed.path
    }
  }
}
