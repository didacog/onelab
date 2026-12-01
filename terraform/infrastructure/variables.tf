variable "libvirt_uri" {
  description = "Remote libvirt connection URI"
  type        = string
  default     = "qemu+sshcmd://vmhost/system"
}

variable "pool_name" {
  description = "Laboratory storage pool name"
  type        = string
  default     = "onelab"
}

variable "pool_path" {
  description = "Laboratory storage directory on the hypervisor"
  type        = string
  default     = "/var/lib/libvirt/images/onelab"
}

variable "networks" {
  description = "Laboratory virtual network definitions"

  type = map(object({
    bridge = string
    cidr   = optional(string)
    nat    = optional(bool, false)
    dhcp   = optional(bool, false)
  }))

  default = {
    mgmt = {
      bridge = "virbr-one-mgmt"
      cidr   = "10.150.0.0/24"
      nat    = true
      dhcp   = true
    }

    storage = {
      bridge = "virbr-one-stor"
      cidr   = "10.150.1.0/24"
    }

    workload = {
      bridge = "virbr-one-work"
    }
  }
}

variable "images" {
  description = "Base operating system images"

  type = map(object({
    url = string
  }))

  default = {
    ubuntu2404 = {
      url = "https://cloud-images.ubuntu.com/releases/noble/release-20260926/ubuntu-24.04-server-cloudimg-amd64.img"
    }
  }
}
