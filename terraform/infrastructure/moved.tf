moved {
  from = libvirt_volume.test_root
  to   = module.nodes["one-test01"].libvirt_volume.root
}

moved {
  from = libvirt_cloudinit_disk.test
  to   = module.nodes["one-test01"].libvirt_cloudinit_disk.seed
}

moved {
  from = libvirt_volume.test_cloudinit
  to   = module.nodes["one-test01"].libvirt_volume.cloudinit
}

moved {
  from = libvirt_domain.test
  to   = module.nodes["one-test01"].libvirt_domain.vm
}
