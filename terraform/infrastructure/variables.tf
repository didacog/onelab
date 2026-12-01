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
