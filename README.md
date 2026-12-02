# onelab

A small, reproducible OpenNebula cloud on a remote Linux KVM host, managed from macOS or Linux. Built for hands-on cloud systems engineering: Terraform provisions five nested guests; Ansible configures Linux, NFS and OVS; OneDeploy installs OpenNebula.

![onelab architecture](docs/onelab.svg)

## Lab baseline

- OpenNebula **7.4.1 Community Edition**, installed and monitored through FireEdge/Sunstone. OneFlow, OneGate, OneForm, Guacamole and the core services are running.
- Ubuntu 24.04 LTS, libvirt 10.0, QEMU 8.2, OVS 3.3.9; shared NFSv4.2 with root squashing.
- Terraform 1.17.2, `dmacvicar/libvirt` 0.9.9; OneDeploy `release-2.0.0` as a Git submodule.
- Infrastructure Ansible 15.0.0/Core 2.22.0 (Python 3.15); OneDeploy Core 2.18.x (exact patch from `requirements.lock`, Python 3.12). Core 2.18 avoids the observed 2.19 templating/delegation failures and satisfies the pinned collection minimums. It is an EOL lab dependency, not a production recommendation.

| Node | Management | Storage | vCPU | RAM | Root disk | Purpose |
|---|---|---|---:|---:|---:|---|
| `one-fe01` | 10.150.0.10 | 10.150.1.10 | 4 | 16 GiB | 100 GiB | Frontend, SQLite, API/UI |
| `one-kvm01` | 10.150.0.21 | 10.150.1.21 | 4 | 12 GiB | 80 GiB | Nested KVM, OVS |
| `one-kvm02` | 10.150.0.22 | 10.150.1.22 | 4 | 12 GiB | 80 GiB | Nested KVM, OVS |
| `one-storage01` | 10.150.0.30 | 10.150.1.30 | 2 | 4 GiB | 20 GiB | NFS, additional 200 GiB disk |
| `one-ops01` | 10.150.0.40 | — | 2 | 4 GiB | 40 GiB | Reserved for operations |

Datastores 0 (system) and 1 (image) use the shared transfer driver; datastore 2 (files) uses SSH. The frontend has symlinks for 1 and 2, the compute nodes for 0 and 1. They all use the same mounted NFS export and share its capacity, not three separate 200 GiB disks. The OVS transport is ready, but OpenNebula virtual networks, guest workloads, transfers and migration remain to be tested.

## Prerequisites

This repository is designed around the existing **vmhost** hypervisor and fixed addresses, not a generic cloud installer. Controller support: macOS with Homebrew, or Linux with APT or DNF; `make` and Git must be available to clone/run the repository. Apple Silicon macOS was used for the manual qualification; other controller platforms and the Makefile workflow require validation. The provider must publish a binary for the controller platform. No local KVM installation is required on the controller.

Prepare the remote host separately (already done on vmhost):

- Ubuntu 24.04 x86-64, libvirt/QEMU/KVM, Intel nested virtualization (`nested=Y`), sufficient RAM/CPU and free disk space. This lab allocates 48 GiB RAM to its guests; root and data disks are thin-provisioned with a total nominal capacity of 520 GiB. Monitor the actual storage consumption.
- The ext4 data filesystem must be mounted at `/var/lib/libvirt/images`; the existing writable pool directory `/var/lib/libvirt/images/onelab` must exist. On a new prepared vmhost, create that directory as the remote user only after confirming the data filesystem is mounted.
- SSH alias `vmhost` must resolve to the hypervisor, with key-based authentication and permissions to administer its system libvirt. Guest account: `username`, with the SSH public key at `~/.ssh/id_ed25519.pub`. The SSH client must have access to its matching private key.
- Existing networks on vmhost must not conflict with 10.150.0.0/24 or 10.150.1.0/24. The 10.150.2.0/24 range is reserved for future workloads, not assigned to a libvirt bridge IP.
- Internet access for dependencies, Ubuntu cloud image, Ubuntu/OpenNebula package repositories and the OneDeploy collection downloads. The pinned image URL and 7.4 package series are upstream resources: availability and future patch-level changes are not controlled by this repo.

Example `~/.ssh/config` on a new controller (use your actual vmhost hostname/IP if different):

```sshconfig
Host vmhost
    HostName 192.168.200.100
    User username
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
```

Verify the hypervisor SSH fingerprint independently on first access, then:

```sh
ssh vmhost hostname
virsh -c qemu+ssh://vmhost/system list --all
```

Terraform uses `qemu+sshcmd://vmhost/system`; the wrapper uses `qemu+ssh://vmhost/system` for libvirt diagnostics. Both must reach the same host. The wrapper assumes the committed default topology, local backend and default workspace. Do not apply alternate tfvars or point the SSH alias at a different machine without reviewing the Terraform state and wrapper.

## Quick start

```sh
git clone --recurse-submodules git@github.com:YOUR_ACCOUNT/onelab.git
cd onelab
make deps
# If no encrypted vault file was restored:
make vault
make check
make deploy
make status
make ui
```

`make deps` installs controller tools, uses the pinned Terraform CLI (downloads and checks its SHA256 against HashiCorp's published checksum file if necessary), initializes the committed OneDeploy submodule and creates two separate repo-local Python environments using uv. The OneDeploy lockfile must already be captured from the working original controller. The upstream collection lockfile is used unmodified. Infrastructure Ansible is pinned at the package and Core versions; its remaining Python dependencies are resolved by uv. Terraform provider selection is pinned in the existing Terraform configuration and lockfile.

`make vault` creates `ansible/one-deploy/group_vars/all/vault.yml` interactively. Enter `one_pass: "YOUR_CHOSEN_PASSWORD"` in the editor. Choose a separate Vault encryption password. If this file is already present, skip `make vault`. The deployment prompts for the Vault password for syntax validation and again for the actual playbook. Do not confuse it with the Sunstone login password.

`make deploy` executes the existing steps in order:

1. Check remote host, vault, dependency versions, ownership and Terraform configuration; create a saved plan and refuse deletes/replacements.
2. Apply Terraform with parallelism 2 and back up state.
3. Generate the infrastructure Ansible inventory from Terraform; compare it with the committed OneDeploy inventory.
4. Obtain guest SSH public keys through libvirt's QEMU guest agent, populate a repository-local `known_hosts`, and wait for cloud-init.
5. Run `common.yml`, `hosts.yml`, `storage.yml`, `storage-clients.yml`, `workload-network.yml` and OneDeploy `main`. Formatting permission is granted only to the existing guarded NFS role (its inventory-selected blank 200 GiB disk); its safeguards must remain intact.

The controller's personal `known_hosts` is not modified, and SSH host-key checking remains enabled. If guest-agent key collection or any playbook fails, stop and inspect the failing operation; rerun `make deploy` after correction. Do not bypass the checks.

`make keys` retrieves guest keys for an already provisioned lab without rerunning Terraform or Ansible. `make ui` opens a loopback-only SSH tunnel; visit <http://localhost:2616> and log in as `oneadmin` using `one_pass`. Press Ctrl+C to close the tunnel.

## Destroy / redeploy

```sh
make destroy
# Read the Terraform plan and type DESTROY ONELAB to confirm.
make deploy
```

**Destroy is destructive.** It removes the five L1 guests, root overlays, seed volumes, the 200 GiB NFS data disk, and the lab networks. It also deletes all OpenNebula database and workload data inside those guests. The protected base image and its pool remain tracked in Terraform state, making a later deployment faster. The original remote storage directory and unrelated libvirt resources are not removed.

The wrapper uses a targeted destroy plan because the existing base-image resource is protected by `prevent_destroy`. It accepts deletion only of `module.nodes[...]` and `libvirt_network.lab[...]` resources, and will stop rather than apply if the provider/graph produces an unexpected action. Do not remove the protection or run an unrestricted destroy to work around that guard. This operation is not a guest-data backup. Workload-aware cleanup is outside this baseline.

## State and Git

Terraform state is **not** version-controlled. `make backup-state` saves a private snapshot under `.onelab/backups/`. Copy the latest snapshot to separate secure storage before migrating controllers. Keep an actual data backup separately if needed.

A fresh clone can provision a clean vmhost. To manage the same existing lab (including a destroyed lab with its retained pool/image), restore the latest original state into `terraform/infrastructure/terraform.tfstate` **before** running `make check`, `make deploy` or `make destroy`. Do not overwrite an existing state file or use two controllers against the same cloud concurrently. The wrapper refuses known lab domains, networks, pool or volumes that exist without matching state; never delete existing resources just to bypass this check.

Commit source, `.gitmodules`, the OneDeploy gitlink, `.terraform.lock.hcl`, inventories/roles, and the qualified OneDeploy `requirements.lock`. Keep virtual environments, generated inventories, local tools, state, plans, runtime logs, host keys and unencrypted credentials out of Git. An encrypted Vault file can be included in a private repository if desired; the Vault password must always remain outside Git. Alternatively ignore the vault file and recreate it on a fresh controller.

To publish from the original checkout, create an empty private GitHub repository named `onelab`, configure your GitHub SSH key, and run (replace `YOUR_ACCOUNT`):

```sh
git remote -v
git remote add origin git@github.com:YOUR_ACCOUNT/onelab.git  # only if origin is absent
git push -u origin master --follow-tags
```

Keep the current branch name; substitute `main` if that is your branch. For later synchronization, review the changes, stage only intended source files, commit, and run `git push`. To update another clone, use `git pull --ff-only` followed by `git submodule update --init --recursive`. Never run deployment concurrently from both clones.

## Repository structure

```text
onelab/
├── Makefile
├── README.md
├── docs/onelab.svg
├── scripts/                    # controller bootstrap and lifecycle wrapper
├── terraform/
│   ├── infrastructure/        # libvirt infrastructure and inventory output
│   └── modules/libvirt-vm/
└── ansible/
    ├── inventory/
    ├── roles/
    ├── playbooks/
    └── one-deploy/
        ├── ansible.cfg
        ├── inventory.yml
        ├── requirements.lock
        └── upstream/           # pinned Git submodule
```

## Qualification boundary

Manual Terraform and Ansible deployment completed successfully, both KVM hosts report online, Sunstone login works, NFS and OVS were qualified, and the final OneDeploy execution reported **291 OK, zero changed, zero failures**. The Makefile wrapper is a new automation layer: its syntax and selected guards can be tested locally, but a real clean clone/deploy/destroy/redeploy cycle is required to qualify the wrapper. No OpenNebula workload operation is performed by this baseline.
