resource "libvirt_volume" "base" {
  for_each = var.images

  name = "${each.key}-base.qcow2"
  pool = libvirt_pool.lab.name

  target = {
    format = {
      type = "qcow2"
    }
  }

  create = {
    content = {
      url = each.value.url
    }
  }

  lifecycle {
    prevent_destroy = true
  }
}
