#
# Provider
#
variable "libvirt_uri" {
  description = "Remote libvirt connection URI"
  type        = string
}
#
# Disk pools
#
variable "pool_name" {
  description = "Laboratory storage pool name"
  type        = string
  default     = "onelab"
}

variable "pool_path" {
  description = "Laboratory storage directory on the hypervisor"
  type        = string
}
#
# Networks
#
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
#
# Base images
#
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
#
# SSH auth
#
variable "ssh_public_key_path" {
  description = "SSH public key for laboratory VMs"
  type        = string
  default     = "~/.ssh/id_ed25519.pub"
}

variable "vm_user" {
  description = "Administrative user for laboratory VMs"
  type        = string
  default     = "ubuntu"
}

variable "ssh_jump" {
  description = "SSH jump target (host or user@host) for guest access"
  type        = string
}
#
# Optional PCI passthrough
#

variable "pci_host_devices" {
  description = "Host PCI devices assigned to individual laboratory compute nodes"
  type        = map(list(string))
  default     = {}
  nullable    = false

  validation {
    condition = alltrue([
      for node in keys(var.pci_host_devices) :
      contains([
        for name, spec in local.lab_node_specs :
        name if spec.role == "kvm"
      ], node)
    ])

    error_message = "PCI devices can only be assigned to existing KVM compute nodes."
  }

  validation {
    condition = length(distinct([
      for pci in flatten(values(var.pci_host_devices)) :
      lower(pci)
    ])) == length(flatten(values(var.pci_host_devices)))

    error_message = "A physical PCI device cannot be assigned more than once."
  }
}
