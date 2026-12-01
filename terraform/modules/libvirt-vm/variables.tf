variable "vm" {
  description = "Virtual machine configuration"

  type = object({
    name        = string
    description = optional(string, "")
    vcpu        = number
    memory_mib  = number
    disk_gib    = number
    cpu_mode    = optional(string, "host-passthrough")
    running     = optional(bool, true)
    autostart   = optional(bool)

    data_disks = optional(map(object({
      capacity_gib = number
    })), {})

    interfaces = list(object({
      key           = string
      network       = string
      mac           = string
      name          = string
      dhcp4         = optional(bool, false)
      dhcp6         = optional(bool, false)
      addresses     = optional(list(string), [])
      gateway       = optional(string)
      nameservers   = optional(list(string), [])
      boot_optional = optional(bool, false)
      link_local    = optional(list(string))
    }))
  })
}

variable "pool_name" {
  description = "Libvirt storage pool"
  type        = string
}

variable "base_image_path" {
  description = "Remote QCOW2 backing image path"
  type        = string
}

variable "ssh_user" {
  description = "Administrative user"
  type        = string
}

variable "ssh_public_key" {
  description = "SSH public key"
  type        = string
}

variable "packages" {
  description = "Packages installed during cloud-init"
  type        = list(string)
  default     = ["qemu-guest-agent"]
}
