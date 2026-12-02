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

This lab uses a fixed five-node topology on a configurable remote hypervisor (`VMHOST`), not an arbitrary cloud installer. Controller support is intended for macOS with Homebrew or Linux with APT or DNF. Git and `make` must be available. The provider must publish a binary for the controller platform. No local KVM installation is required on the controller.

Prepare the remote host separately:

- Ubuntu 24.04 x86-64, libvirt/QEMU/KVM, Intel nested virtualization (`nested=Y`), sufficient RAM/CPU and free disk space. This lab allocates 48 GiB RAM to its guests; root and data disks have 520 GiB of nominal thin-provisioned capacity. Monitor actual storage consumption.
- Prepare a dedicated pool directory on an existing mounted filesystem. Set `VMHOST_STORAGE_MOUNT` to its actual mountpoint and `VMHOST_STORAGE_PATH` to the dedicated directory below it. The wrapper verifies the mount and refuses untracked files. Do not select a directory containing unrelated volumes. For a root-filesystem deployment the mountpoint is `/`; if the pool is on a separate filesystem, explicitly configure that mountpoint.
- SSH access to the hypervisor with key-based authentication and permission to administer system libvirt. The controller must also have access to the private key matching `VM_SSH_PUBLIC_KEY_FILE` for guest SSH. Configure the guest identity in SSH configuration if it is not a default key.
- Existing networks must not conflict with 10.150.0.0/24 or 10.150.1.0/24. The 10.150.2.0/24 range is reserved for future workloads, not assigned to a libvirt bridge IP.
- Internet access for dependencies, Ubuntu cloud image, Ubuntu/OpenNebula package repositories and the OneDeploy collection downloads. The pinned image URL and 7.4 package series are upstream resources: availability and future patch-level changes are not controlled by this repo.

Example `~/.ssh/config` (replace the example address with your hypervisor's address):

```sshconfig
Host vmhost
    HostName 192.0.2.10
    User youruser
    IdentityFile ~/.ssh/id_ed25519
    IdentitiesOnly yes
```

Verify the hypervisor SSH fingerprint independently on first access, then test:

```sh
ssh vmhost hostname
virsh -c qemu+ssh://vmhost/system list --all
```

With the example configuration, Terraform uses `qemu+sshcmd://vmhost/system`; the wrapper uses `qemu+ssh://vmhost/system`. Both must reach the same host. An explicit `VMHOST_USER` is included in both URIs and the SSH jump target. Leave it empty to use your SSH config. IPv6 literals and custom ports should be configured using an SSH alias. The lifecycle wrapper supports only the fixed lab topology, default local Terraform workspace and its own variable inputs, not alternate tfvars or `TF_VAR_*`/Terraform CLI overrides.

## Quick start

```sh
git clone --recurse-submodules https://github.com/YOUR_ACCOUNT/onelab.git
cd onelab
install -m 600 .env.example .env
# Edit .env for your prepared hypervisor and guest SSH key.
vi .env
make deps
make check
make plan
make deploy
make status
make ui
```

`.env` is trusted local Bash syntax, not a general-purpose dotenv parser. It is never tracked. Exported environment variables override the file, allowing automation without creating it. `make deps` and `make help` do not require configuration.

| Setting | Purpose |
|---|---|
| `VMHOST` | Required SSH hostname, IPv4 address or SSH alias |
| `VMHOST_USER` | Optional hypervisor SSH user; empty uses SSH config |
| `VM_USERNAME` | Guest administrator account, default `ubuntu` |
| `VM_SSH_PUBLIC_KEY_FILE` | Absolute local path to a single OpenSSH public key |
| `VMHOST_STORAGE_MOUNT` | Existing remote mountpoint, default `/` |
| `VMHOST_STORAGE_PATH` | Dedicated pool directory, default `/var/lib/libvirt/images/onelab` |
| `SUNSTONE_LOCAL_PORT` | Loopback tunnel port, default `2616` |
| `ONEADMIN_PASSWORD` | Optional OpenNebula administrator password |
| `ONELAB_VAULT_FILE` | Optional absolute path to a local encrypted Vault, default `.onelab/vault.yml` |
| `ANSIBLE_VAULT_PASSWORD_FILE` | Optional absolute path to the Vault password file |

Use a new `.env` only for a new lab. For an existing lab, preserve its original SSH alias, guest username, public key contents, mount and pool path; do not change these to the example defaults. Restore the original Terraform state if moving controllers. The wrapper checks resource UUIDs and refuses mismatches. Changing cloud-init identity or SSH key content on existing guests can require replacement, which the deploy plan guard refuses.

`make deps` installs controller tools, uses the pinned Terraform CLI (downloads and checks its SHA256 against HashiCorp's published checksum file if necessary), initializes the committed OneDeploy submodule and creates two separate repo-local Python environments using uv. The upstream collection lockfile is used unmodified. Infrastructure Ansible is pinned at the package and Core versions; its remaining Python dependencies are resolved by uv. Terraform provider selection is pinned in the existing Terraform configuration and lockfile.

### Credentials (Vault optional)

`make deploy` resolves the `oneadmin` password before applying Terraform, in this order:

1. Nonempty `ONEADMIN_PASSWORD` from the environment or `.env`. For automation, prefer a secret manager injecting an environment variable. Keep `.env` private (0600) if storing a password there.
2. An existing encrypted `ONELAB_VAULT_FILE` (default `.onelab/vault.yml`). Create it with `make vault`, entering YAML `one_pass: "YOUR_CHOSEN_PASSWORD"` in the editor. Choose a separate Vault encryption password. Set `ANSIBLE_VAULT_PASSWORD_FILE` to a trusted local password file to avoid a prompt; otherwise Vault prompts once. Keep custom Vault files outside the repository or inside `.onelab/`.
3. An interactive, hidden password and confirmation prompt. Noninteractive deployment without a credential fails before any apply.

The password is not passed in CLI arguments, persisted in generated inventory or sent to Terraform. Vault decryption is captured in memory and the password is exposed to the OneDeploy subprocess through its environment, using an Ansible environment lookup. As with all environment secrets, a privileged process or same-account debugger may be able to inspect it. Avoid debug/verbose secret logging, and never publish deployment logs without inspection. `make check`, `make plan`, `make keys`, `make status`, `make ui`, `make backup-state` and `make destroy` do not require a Vault password. Use the existing `oneadmin` password for redeploying an existing cloud unless you intentionally want to change it.

If upgrading from a checkout that used `ansible/one-deploy/group_vars/all/vault.yml`, preserve that encrypted file privately and move it to `.onelab/vault.yml` before using the wrapper. Do not overwrite another Vault. If it was tracked, remove it from the index and sanitize any Git history before publishing.

### Deployment

`make check` validates connectivity, existing state identity, Terraform configuration and OneDeploy syntax. `make plan` refreshes and previews Terraform without applying; it refuses a plan containing deletes or replacements. Review any changes before deploying.

`make deploy` executes the existing steps in order:

1. Check remote host, dependency versions, ownership, Terraform configuration and OneDeploy syntax; resolve credentials; create a saved plan and refuse deletes/replacements.
2. Apply Terraform with parallelism 2 and back up state.
3. Generate the infrastructure Ansible inventory from Terraform; generate a private OneDeploy inventory using the same connection settings and compare it with Terraform.
4. Obtain guest SSH public keys through libvirt's QEMU guest agent, populate a repository-local `known_hosts`, and wait for cloud-init.
5. Run `common.yml`, `hosts.yml`, `storage.yml`, `storage-clients.yml`, `workload-network.yml` and OneDeploy `main`. Formatting permission is granted only to the existing guarded NFS role (its inventory-selected blank 200 GiB disk); its safeguards remain intact.

The controller's personal `known_hosts` is not modified, and SSH host-key checking remains enabled. If guest-agent key collection or any playbook fails, stop and inspect the failing operation; rerun `make deploy` after correction. Do not bypass the checks.

`make keys` retrieves guest keys for an already provisioned lab without rerunning Terraform or Ansible. `make ui` opens a loopback-only SSH tunnel; visit <http://localhost:2616> (or the configured local port) and log in as `oneadmin`. Press Ctrl+C to close the tunnel.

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

A fresh clone is intended to provision a clean, prepared hypervisor. To manage the same existing lab (including a destroyed lab with its retained pool/image), restore the latest original state into `terraform/infrastructure/terraform.tfstate` **before** running `make check`, `make deploy` or `make destroy`. Do not overwrite an existing state file or use two controllers against the same cloud concurrently. The wrapper refuses known lab domains, networks, pool or volumes that exist without matching state; never delete existing resources just to bypass this check.

Commit source, `.gitmodules`, the OneDeploy gitlink, `.terraform.lock.hcl`, inventories/roles, and the qualified OneDeploy `requirements.lock`. Keep virtual environments, generated inventories, local tools, state, plans, runtime logs, host keys and unencrypted credentials out of Git. Keep `.env`, encrypted Vault files and Vault password files outside Git as well. If a secret or private configuration was previously committed, removing it in a later commit does not remove it from history; sanitize history before publication.

To publish from the original checkout, create an empty GitHub repository named `onelab`, configure your GitHub SSH key, and run (replace `YOUR_ACCOUNT`):

```sh
git remote -v
git remote add origin git@github.com:YOUR_ACCOUNT/onelab.git  # only if origin is absent
git push -u origin master --follow-tags
```

Keep the current branch name; substitute `main` if that is your branch. For later synchronization, review the changes, stage only intended source files, commit, and run `git push`. To update another clone, use `git pull --ff-only` followed by `git submodule update --init --recursive`. Never run deployment concurrently from both clones.

## Repository structure

```text
onelab/
├── .env.example
├── LICENSE
├── Makefile
├── README.md
├── docs/onelab.svg
├── scripts/                    # configuration, bootstrap and lifecycle wrapper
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

## Offline controller tests

After `make deps`, run:

```sh
.venv/infrastructure/bin/python tests/test_portability.py
```

These tests simulate Terraform, libvirt, SSH and Ansible to exercise configuration precedence, inventory drift, credential routing and plan guards without contacting a hypervisor. They do not replace real provider, OneDeploy or lifecycle qualification.

## Qualification boundary

The original lab was deployed manually and through the Makefile on an Apple Silicon macOS controller. Both KVM hosts reported online, Sunstone login worked, NFS and OVS were qualified, and the final OneDeploy execution reported **291 OK, zero changed, zero failures**. The portable configuration and optional credential paths require requalification against a real lab. Full clean-clone/deploy/destroy/redeploy, Linux controller compatibility and OpenNebula workload operations remain unqualified. This is a learning lab, not a production-hardened cloud.

## License

The original source and documentation in this repository are provided under the [MIT License](LICENSE). The OneDeploy Git submodule and all third-party dependencies remain subject to their own licenses and copyright notices.
