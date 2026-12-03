# onelab

An automated, multi-node OpenNebula testing and learning environment running on nested KVM/libvirt, using Terraform, Ansible and upstream OneDeploy.

Designed for local or remote laboratory environments, not production deployments.

![onelab architecture](docs/onelab.svg)

## Overview

- OpenNebula 7.4 Community Edition on Ubuntu 24.04 LTS.
- One frontend, two nested KVM compute nodes, one NFS storage node and one operations node.
- Dedicated management, storage and OVS workload networks.
- Automated deployment, configuration, SSH key management and teardown through a Makefile.
- Pinned Terraform provider and OneDeploy release, with isolated Ansible environments.
- Optional NVIDIA GPU passthrough with automated native/VFIO switching on the hypervisor.

## Requirements

- **Controller:** macOS (Homebrew) or Linux (APT/DNF), Git, Make and SSH access.
- **Hypervisor:** Ubuntu 24.04 x86-64, Intel KVM with nested virtualization enabled (`nested=Y`), and system libvirt access over SSH.
- **Resources:** 16 vCPUs and 48 GiB RAM allocated across the guests, plus 520 GiB of nominal thin-provisioned disk capacity. Allow additional resources for the hypervisor.
- **Storage:** a dedicated pool directory on an existing mounted filesystem. Do not reuse a directory containing unrelated volumes.
- **Networking:** no conflicts with `10.150.0.0/24` or `10.150.1.0/24`; `10.150.2.0/24` is reserved for workloads. Internet access is required for dependencies, images and packages.

## Quick start

Configure key-based SSH access to the hypervisor, verifying its host fingerprint on first connection. An SSH alias such as `vmhost` can define the remote address, user, port and identity in `~/.ssh/config`.

```sh
git clone --recurse-submodules https://github.com/didacog/onelab.git
cd onelab
install -m 600 .env.example .env
vi .env

make deps
make check
make plan
make deploy
make status
make ui
```

Set `VMHOST`, `VMHOST_STORAGE_MOUNT`, `VMHOST_STORAGE_PATH` and `VM_SSH_PUBLIC_KEY_FILE` in `.env`. See [.env.example](.env.example) for the available settings. `.env` uses trusted Bash syntax; exported environment variables take precedence.

Review the Terraform plan before deploying. Deployment refuses resource deletions and replacements, validates storage identity before initialization, and obtains guest SSH host keys through the QEMU guest agent.

Open <http://localhost:2616> (or the configured local port) and log in as `oneadmin`. Press Ctrl+C to close the SSH tunnel.

## Credentials

Vault is optional. `make deploy` resolves the `oneadmin` password in this order:

1. `ONEADMIN_PASSWORD` from the environment or private `.env`.
2. A local encrypted Vault (`make vault` creates `.onelab/vault.yml` by default; enter `one_pass: "YOUR_CHOSEN_PASSWORD"` in the editor). Optionally set `ANSIBLE_VAULT_PASSWORD_FILE`.
3. A secure interactive password prompt. Noninteractive deployment without credentials fails.

Use the existing password when redeploying unless intentionally changing it. Never commit passwords, Vault files or `.env`.

## Optional GPU passthrough

Requires an enabled IOMMU (Intel VT-d), suitable PCI isolation and sudo access on the hypervisor. The switching utility currently supports a four-function NVIDIA GPU with separate host graphics.

Configure the physical PCI addresses and target compute node in `.env`, for example:

```sh
VM_PCI_HOST_DEVICES='{"one-kvm01":["0000:01:00.0","0000:01:00.1","0000:01:00.2","0000:01:00.3"]}'
```

`make deploy` installs the GPU utility and prepares VFIO before applying the Terraform plan. Leave `VM_PCI_HOST_DEVICES='{}'` for CPU-only deployments.

```sh
make gpu-install   # Install/update the hypervisor GPU utility
make gpu-status    # Show GPU ownership and power state
make gpu-vfio      # Prepare GPU for passthrough
make gpu-native    # Restore native GPU ownership
```

Stop running VMs before changing GPU ownership. Switching may restart the hypervisor's graphical session. Native restoration is explicit, not part of `make destroy`.

## Operations

```sh
make help          # List all available commands
make keys          # Refresh trusted guest SSH host keys
make backup-state  # Save a private Terraform state snapshot
make destroy       # Review and confirm destructive teardown
```

**Destroy deletes all lab VMs, their disks (including NFS data and the OpenNebula database) and lab networks.** The base image and libvirt pool are retained. Type `DESTROY ONELAB` only after reviewing the plan. Run `make deploy` to recreate the lab.

Keep Terraform state and `.onelab/` private. When managing an existing lab from a new checkout, restore its original Terraform state to `terraform/infrastructure/terraform.tfstate` and preserve the original configuration. Do not run multiple controllers against the same lab. A state snapshot is not a data backup.

## Qualification

Tested from macOS against a remote Ubuntu 24.04 hypervisor running OpenNebula 7.4.1 CE, including NVIDIA Quadro RTX 3000 passthrough to a compute node, CUDA execution, GPU reuse after VM restart and native/VFIO switching without host reboot. Nested GPU passthrough to OpenNebula workloads is not yet qualified.

## License

[MIT](LICENSE). OneDeploy and third-party dependencies retain their respective licenses.
