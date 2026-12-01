resource "libvirt_network" "lab" {
  for_each = var.networks

  name      = "onelab-${each.key}"
  autostart = true

  bridge = {
    name  = each.value.bridge
    stp   = "on"
    delay = "0"
  }

  forward = each.value.nat ? {
    mode = "nat"
  } : null

  ips = each.value.cidr != null ? [
    {
      address = cidrhost(each.value.cidr, 1)
      prefix  = tonumber(split("/", each.value.cidr)[1])

      dhcp = each.value.dhcp ? {
        ranges = [
          {
            start = cidrhost(each.value.cidr, 100)
            end   = cidrhost(each.value.cidr, 199)
          }
        ]
      } : null
    }
  ] : null
}
