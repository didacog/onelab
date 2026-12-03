#!/usr/bin/env bash
set -euo pipefail
umask 077
# Ansible requires a UTF-8 locale.
if [[ "$(locale charmap 2>/dev/null)" != "UTF-8" ]]; then
    for candidate in C.UTF-8 en_US.UTF-8 C.utf8; do
        if [[ "$(LC_ALL="$candidate" locale charmap 2>/dev/null)" == "UTF-8" ]]; then
            export LC_ALL="$candidate"
            break
        fi
    done
fi

if [[ "$(locale charmap 2>/dev/null)" != "UTF-8" ]]; then
    printf '[x] No usable UTF-8 locale found.\n' >&2
    exit 1
fi
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
export PATH="$ROOT/.tools/bin:$PATH"
TF="$ROOT/terraform/infrastructure"
ANS="$ROOT/ansible"
OD="$ANS/one-deploy"
INF="$ROOT/.venv/infrastructure/bin"
ONE="$ROOT/.venv/one-deploy/bin"
LOCAL="$ROOT/.onelab"
STATE="$TF/terraform.tfstate"
mkdir -p "$LOCAL" "$LOCAL/backups"
chmod 700 "$LOCAL" "$LOCAL/backups"
log() { printf '[OK] %s\n' "$*"; }
fail() { printf '[x] %s\n' "$*" >&2; exit 1; }
source "$ROOT/scripts/config.sh"
load_config
prepare_terraform_env
ONE_INVENTORY="$LOCAL/one-deploy.generated.yml"
source "$ROOT/scripts/gpu.sh"

tf() { terraform -chdir="$TF" "$@"; }
vir() { LC_ALL=C virsh -c "$URI" "$@"; }
lock() {
  mkdir "$LOCAL/operation.lock" 2>/dev/null || fail 'Another operation is running, or a stale .onelab/operation.lock exists.'
  trap 'rmdir "$LOCAL/operation.lock"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}
check_deps() {
  for c in terraform jq virsh ssh ssh-keygen; do command -v "$c" >/dev/null || fail "Missing $c; run make deps"; done
  [[ -x "$INF/ansible-playbook" && -x "$ONE/ansible-playbook" ]] || fail 'Run make deps first.'
  "$INF/python" -c 'import ansible.release; assert ansible.release.__version__ == "2.22.0"'
  "$ONE/python" -c 'import ansible.release; assert ansible.release.__version__.startswith("2.18.")'
  [[ -f "$OD/upstream/ansible_collections/opennebula/deploy/playbooks/main.yml" ]] || fail 'OneDeploy collection unavailable; run make deps.'
}
check_vault() {
  [[ -s "$VAULT" ]] || fail 'Missing encrypted credentials; run make vault or select another credential mode.'
  [[ $(head -n 1 "$VAULT") == '$ANSIBLE_VAULT;'* ]] || fail 'Vault file is not encrypted.'
}
vault_args() {
  if [[ -n "$ANSIBLE_VAULT_PASSWORD_FILE" ]]; then
    [[ -s "$ANSIBLE_VAULT_PASSWORD_FILE" ]] || fail 'Vault password file is missing or empty.'
    VAULT_ARGS=(--vault-password-file "$ANSIBLE_VAULT_PASSWORD_FILE")
  else
    VAULT_ARGS=(--ask-vault-pass)
  fi
}
resolve_password() {
  if [[ -n "$ONEADMIN_PASSWORD" ]]; then
    : # Explicit environment/.env credentials take precedence.
  elif [[ -e "$VAULT" ]]; then
    check_vault
    vault_args
    # Decrypt only into a pipe; do not write plaintext files or pass secrets in argv.
    ONEADMIN_PASSWORD=$("$ONE/ansible-vault" view "${VAULT_ARGS[@]}" "$VAULT" |
      "$ONE/python" -c 'import sys,yaml
try:
    data = yaml.safe_load(sys.stdin)
    password = data["one_pass"]
    if not isinstance(password, str) or not password or any(c in password for c in "\r\n\0"):
        raise ValueError()
except Exception:
    sys.exit("Invalid Vault content: expected a nonempty one_pass string")
sys.stdout.write(password)') || fail 'Unable to load Vault credentials.'
  else
    [[ -t 0 ]] || fail 'Set ONEADMIN_PASSWORD or create a local Vault for noninteractive deployment.'
    local confirm
    IFS= read -r -s -p 'OpenNebula oneadmin password: ' ONEADMIN_PASSWORD || fail 'Password input cancelled.'
    printf '\n' >&2
    IFS= read -r -s -p 'Confirm oneadmin password: ' confirm || fail 'Password input cancelled.'
    printf '\n' >&2
    [[ "$ONEADMIN_PASSWORD" == "$confirm" ]] || fail 'Passwords do not match.'
  fi
  [[ -n "$ONEADMIN_PASSWORD" && "$ONEADMIN_PASSWORD" != *$'\n'* && "$ONEADMIN_PASSWORD" != *$'\r'* ]] || fail 'A nonempty single-line oneadmin password is required.'
}
check_host() {
  [[ $(tf workspace show) == default ]] || fail 'Only the existing default local Terraform workspace is supported.'
  ssh -o BatchMode=yes -o ConnectTimeout=10 "$SSH_TARGET" true
  vir list --all >/dev/null
  # Paths have already been validated by config.sh before interpolation into the remote shell.
  ssh -o BatchMode=yes "$SSH_TARGET" "test -c /dev/kvm && test \"\$(cat /sys/module/kvm_intel/parameters/nested)\" = Y && mountpoint -q '$VMHOST_STORAGE_MOUNT' && test -d '$VMHOST_STORAGE_PATH' && test \"\$(findmnt -n -o TARGET --target '$VMHOST_STORAGE_PATH')\" = '$VMHOST_STORAGE_MOUNT'" || fail 'Hypervisor: check KVM, nested virtualization, storage mount and pool directory.'
  [[ -s "$VM_SSH_PUBLIC_KEY_FILE" ]] || fail 'Configured SSH public key file is missing or empty.'
  # Refuse to place a private key in cloud-init/Terraform state.
  ssh-keygen -l -f "$VM_SSH_PUBLIC_KEY_FILE" >/dev/null 2>&1 || fail 'Invalid SSH public key.'
  awk 'NR != 1 || $1 !~ /^(ssh-|ecdsa-|sk-)/ || NF < 2 {exit 1} END {if (NR != 1) exit 1}' "$VM_SSH_PUBLIC_KEY_FILE" || fail 'Expected exactly one OpenSSH public key, not a private key.'
}
# Fixed resource topology, configurable host and guest connection parameters.
check_state() {
  local resources='' tracked='{}' addr name actual expected
  if [[ -f "$STATE" ]]; then
    resources=$(tf state list)
    tracked=$(tf show -json)
  fi
  local domains networks pools volumes pool_info
  domains=$(vir list --all --name)
  networks=$(vir net-list --all --name)
  pools=$(vir pool-list --all --name)
  state_identity() {
    jq -er --arg a "$1" --arg k "$2" '[.values.root_module | recurse(.child_modules[]?) | .resources[]? | select(.address == $a) | .values[$k]] | if length == 1 and .[0] != null then .[0] else error("State identity missing") end' <<< "$tracked"
  }
  for name in one-fe01 one-kvm01 one-kvm02 one-storage01 one-ops01; do
    addr="module.nodes[\"$name\"].libvirt_domain.vm"
    if grep -Fxq "$name" <<< "$domains" && ! grep -Fxq "$addr" <<< "$resources"; then
      fail "Untracked existing domain $name; restore the original state or reconcile manually."
    fi
    if grep -Fxq "$addr" <<< "$resources"; then
      expected=$(state_identity "$addr" uuid) || fail "Missing state UUID for $name."
      actual=$(vir domuuid "$name") || fail "Tracked domain $name missing on configured hypervisor."
      [[ "$actual" == "$expected" ]] || fail "Domain UUID mismatch for $name."
    fi
  done
  for name in mgmt storage workload; do
    addr="libvirt_network.lab[\"$name\"]"
    if grep -Fxq "onelab-$name" <<< "$networks" && ! grep -Fxq "$addr" <<< "$resources"; then
      fail "Untracked existing network onelab-$name; restore the original state."
    fi
    if grep -Fxq "$addr" <<< "$resources"; then
      expected=$(state_identity "$addr" id) || fail "Missing state UUID for onelab-$name."
      actual=$(vir net-uuid "onelab-$name") || fail "Tracked network onelab-$name missing on configured hypervisor."
      [[ "$actual" == "$expected" ]] || fail "Network UUID mismatch for onelab-$name."
    fi
  done
  if grep -Fxq onelab <<< "$pools"; then
    grep -Fxq libvirt_pool.lab <<< "$resources" || fail 'Existing onelab pool is not tracked; restore original Terraform state.'
    expected=$(state_identity libvirt_pool.lab id) || fail 'Missing state pool UUID.'
    actual=$(vir pool-uuid onelab) || fail 'Cannot read onelab pool UUID.'
    [[ "$actual" == "$expected" ]] || fail 'Pool UUID mismatch; wrong hypervisor or state.'
    actual=$(vir pool-dumpxml onelab | "$INF/python" -c 'import sys,xml.etree.ElementTree as E; print(E.parse(sys.stdin).findtext("target/path"))')
    [[ "$actual" == "$VMHOST_STORAGE_PATH" ]] || fail 'Unexpected onelab pool path.'
    # Refuse untracked volumes in the dedicated lab pool, not just domain collisions.
    pool_info=$(vir pool-info onelab)
    if grep -Eq '^State:[[:space:]]+running' <<< "$pool_info"; then
      volumes=$(vir vol-list onelab --details)
      while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        actual=$(jq -r --arg n "$name" '[.values.root_module | recurse(.child_modules[]?) | .resources[]? | select(.type == "libvirt_volume" and .values.name == $n)] | length' <<< "$tracked")
        [[ "$actual" == 1 ]] || fail "Untracked volume $name in onelab pool; reconcile before continuing."
      done < <(awk 'NR > 2 && NF {print $1}' <<< "$volumes")
    else
      fail 'The tracked onelab pool is not active; inspect its state before continuing.'
    fi
  else
    if grep -Fxq libvirt_pool.lab <<< "$resources"; then
      fail 'Tracked pool missing on configured hypervisor; reconcile state before continuing.'
    fi
    ssh -o BatchMode=yes "$SSH_TARGET" "entries=\$(ls -A '$VMHOST_STORAGE_PATH') && test -z \"\$entries\"" || fail 'Pool directory contains untracked files.'
  fi
}
backup_state() {
  [[ -s "$STATE" ]] || { printf '[!] No local Terraform state to back up.\n'; return 0; }
  local dest
  dest=$(mktemp "$LOCAL/backups/state-$(date -u +%Y%m%dT%H%M%SZ).XXXXXX")
  if ! tf state pull > "$dest" || ! jq -e '.version and .serial and .lineage' "$dest" >/dev/null; then
    rm -f "$dest"; fail 'State backup failed.'
  fi
  log "Private state snapshot: $dest"
}
ssh_options() {
  [[ -s "$LOCAL/known_hosts" ]] || fail 'Guest host keys missing; run make deploy to establish them.'
  export ANSIBLE_HOST_KEY_CHECKING=True
  # No stale multiplexed sessions from a previous deployment.
  export ANSIBLE_SSH_ARGS="-o ControlMaster=no -o ControlPath=none -o StrictHostKeyChecking=yes -o UserKnownHostsFile=\"$LOCAL/known_hosts\" -o GlobalKnownHostsFile=/dev/null"
}
infra() {
  (cd "$ANS"; export ANSIBLE_CONFIG="$ANS/ansible.cfg"; "$INF/ansible-playbook" "$@")
}
one_inventory() {
  "$INF/python" "$ROOT/scripts/one-inventory.py" "$OD/inventory.yml" "$ONE_INVENTORY" "$VM_USERNAME" "$SSH_TARGET" "$@"
}
syntax_check() {
  [[ ! -e "$OD/group_vars/all/vault.yml" ]] || fail 'Move the legacy Vault file to .onelab/vault.yml before continuing (see README).'
  one_inventory
  (cd "$OD"; export ANSIBLE_CONFIG="$OD/ansible.cfg"; "$ONE/ansible-playbook" -i "$ONE_INVENTORY" opennebula.deploy.main --syntax-check)
}
configure() {
  local inventory="$ANS/inventory/lab.generated.yml" tmp
  mkdir -p "$ANS/inventory"
  tf output -json nodes > "$LOCAL/nodes.json"
  tmp=$(mktemp "$ANS/inventory/.lab-generated.XXXXXX")
  tf output -raw ansible_inventory > "$tmp" || { rm -f "$tmp"; fail 'Inventory generation failed.'; }
  printf '\n' >> "$tmp"
  mv "$tmp" "$inventory"
  one_inventory --infra "$inventory"
  "$INF/python" "$ROOT/scripts/guest-keys.py" "$URI" "$LOCAL/nodes.json" "$LOCAL/known_hosts"
  ssh_options
  (cd "$ANS"; export ANSIBLE_CONFIG="$ANS/ansible.cfg"; "$INF/ansible" all -b -m command -a 'cloud-init status --wait --long')
  infra playbooks/common.yml
  infra playbooks/hosts.yml
  # Existing role validates the inventory-selected disk, size and signatures before formatting.
  infra playbooks/storage.yml -e '{"lab_nfs_allow_format":true}'
  infra playbooks/storage-clients.yml
  infra playbooks/workload-network.yml
  # Only OneDeploy inherits the password, not Terraform, virsh, or infrastructure Ansible.
  (cd "$OD"; export ANSIBLE_CONFIG="$OD/ansible.cfg" ONEADMIN_PASSWORD
    export ANSIBLE_DISPLAY_ARGS_TO_STDOUT=False
    "$ONE/ansible-playbook" -i "$ONE_INVENTORY" opennebula.deploy.main \
      -e '{"one_pass":"{{ lookup(\"ansible.builtin.env\", \"ONEADMIN_PASSWORD\", default=undef()) }}"}')
  unset ONEADMIN_PASSWORD
}
plan_guard() {
  local plan=$1 mode=$2
  # Confirm the real provider target and inputs before any apply.
  tf show -json "$plan" | jq -e \
    --arg uri "$TF_URI" \
    --arg path "$VMHOST_STORAGE_PATH" \
    --arg user "$VM_USERNAME" \
    --arg key "$VM_SSH_PUBLIC_KEY_FILE" \
    --arg jump "$SSH_TARGET" \
    --argjson pci "$VM_PCI_HOST_DEVICES" '
    .variables.libvirt_uri.value == $uri and
    .variables.pool_name.value == "onelab" and
    .variables.pool_path.value == $path and
    .variables.vm_user.value == $user and
    .variables.ssh_public_key_path.value == $key and
    .variables.ssh_jump.value == $jump and
    .variables.pci_host_devices.value == $pci
  ' >/dev/null ||
    fail 'Plan inputs differ from the selected lab configuration; not applying.'

  if [[ "$mode" == deploy ]]; then
    tf show -json "$plan" | jq -e 'all(.resource_changes[]?; (.change.actions | index("delete")) == null)' >/dev/null || fail 'Deploy would delete/replace resources. Review manually; not applied.'
  else
    tf show -json "$plan" | jq -e 'all(.resource_changes[]?; .change.actions == ["no-op"] or .change.actions == ["read"] or (.change.actions == ["delete"] and (.address | test("^(module\\.nodes\\[|libvirt_network\\.lab\\[)"))))' >/dev/null || fail 'Destroy plan contains an unexpected resource or action; not applied.'
  fi
}
case "${1:-help}" in
  gpu-install|gpu-status|gpu-vfio|gpu-native)
    lock; check_deps; check_host; check_state
    case "$1" in
      gpu-install) gpu_install ;;
      gpu-status) gpu_run status ;;
      gpu-vfio) gpu_run vfio ;;
      gpu-native) gpu_run native ;;
    esac ;;
  check)
    lock; check_deps; check_host; check_state
    tf validate
    syntax_check
    log 'Read-only checks passed.' ;;
  vault)
    lock; check_deps
    [[ ! -e "$OD/group_vars/all/vault.yml" ]] || fail 'Move the legacy Vault file to .onelab/vault.yml first.'
    [[ ! -e "$VAULT" ]] || fail 'Vault already exists; use ansible-vault edit with the OneDeploy environment.'
    mkdir -p "$(dirname "$VAULT")"
    printf '%s\n' 'In the editor enter YAML: one_pass: "YOUR_CHOSEN_PASSWORD". Use a separate Vault encryption password.'
    vault_args
    "$ONE/ansible-vault" create "${VAULT_ARGS[@]}" "$VAULT"
    check_vault ;;
  plan)
    lock; check_deps; check_host; check_state
    tf validate

    plan="$LOCAL/preview.tfplan"
    node="${2:-}"
    rc=0

    if [[ -n "$node" ]]; then
      case "$node" in
        one-kvm01|one-kvm02) ;;
        *) fail "Invalid compute node: $node" ;;
      esac

      target="module.nodes[\"$node\"].libvirt_domain.vm"

      tf plan \
        -input=false \
        -detailed-exitcode \
        -target="$target" \
        -out="$plan" || rc=$?
    else
      tf plan \
        -input=false \
        -detailed-exitcode \
        -out="$plan" || rc=$?
    fi

    [[ "$rc" == 0 || "$rc" == 2 ]] || {
      rm -f "$plan"
      fail 'Terraform plan failed.'
    }

    plan_guard "$plan" deploy

    if [[ -n "$node" ]]; then
      tf show -json "$plan" | jq -e --arg addr "$target" '
        all(.resource_changes[]?;
          .change.actions == ["no-op"] or
          .change.actions == ["read"] or
          (
            .address == $addr and
            .change.actions == ["update"]
          )
        )
      ' >/dev/null || {
        rm -f "$plan"
        fail 'Targeted plan contains unexpected resource changes.'
      }

      log "Targeted plan restricted to $node"
    fi

    rm -f "$plan"

    if [[ "$rc" == 0 ]]; then
      log 'Terraform plan has no changes; nothing applied.'
    else
      printf '[!] Terraform plan contains changes; nothing applied. Review before deployment.\n'
    fi
    ;;
  deploy)
    lock; check_deps; check_host; check_state; backup_state
    tf validate
    # Resolve credentials and verify OneDeploy syntax before creating infrastructure.
    syntax_check
    resolve_password
    plan="$LOCAL/deploy.tfplan"
    tf plan -input=false -out="$plan"
    plan_guard "$plan" deploy
    if gpu_configured; then
      gpu_args
      gpu_install
      gpu_run vfio
    fi
    tf apply -input=false -parallelism=2 "$plan"
    rm -f "$plan"
    backup_state
    configure
    log 'Deployment completed; run make status and make ui.' ;;
  destroy)
    lock; check_deps; check_host; check_state
    [[ -s "$STATE" ]] || fail 'No Terraform state; refusing to destroy.'
    backup_state
    plan="$LOCAL/destroy.tfplan"
    tf plan -destroy -input=false -target=module.nodes -target=libvirt_network.lab -out="$plan"
    plan_guard "$plan" destroy
    printf '\n[!] This deletes all five lab VMs and their disks, including the OpenNebula DB, workloads and shared NFS data.\n[!] Only the Terraform pool and base image are retained. The state backup is NOT a data backup.\n'
    read -r -p 'Type DESTROY ONELAB to apply the plan: ' answer
    [[ "$answer" == 'DESTROY ONELAB' ]] || { rm -f "$plan"; fail 'Cancelled.'; }
    tf apply -input=false -parallelism=2 "$plan"
    rm -f "$plan" "$LOCAL/known_hosts" "$LOCAL/nodes.json" "$ANS/inventory/lab.generated.yml" "$ONE_INVENTORY"
    backup_state
    log 'Lab removed; retained pool/base image remain in Terraform state.' ;;
  keys)
    lock; check_deps; check_host; check_state
    [[ -s "$STATE" ]] || fail 'No Terraform state available.'
    tf output -json nodes > "$LOCAL/nodes.json"
    "$INF/python" "$ROOT/scripts/guest-keys.py" "$URI" "$LOCAL/nodes.json" "$LOCAL/known_hosts"
    log 'Guest SSH key file refreshed; personal known_hosts unchanged.' ;;
  status)
    check_deps
    tf state list
    vir list --all
    vir net-list --all
    if [[ -s "$LOCAL/known_hosts" ]]; then
      ssh -J "$SSH_TARGET" -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$LOCAL/known_hosts" -o GlobalKnownHostsFile=/dev/null "$VM_USERNAME@10.150.0.10" 'sudo -iu oneadmin onehost list && sudo -iu oneadmin onedatastore list && sudo -iu oneadmin onevm list'
    else
      printf '[!] Guest host key file absent; cloud CLI status not checked.\n'
    fi ;;
  ui)
    [[ -s "$LOCAL/known_hosts" ]] ||
      fail 'Run make keys for an existing lab, or make deploy for a new lab.'

    printf '%s\n' \
      "Open http://localhost:$SUNSTONE_LOCAL_PORT in your browser. Ctrl-C closes the tunnel."

    trap 'printf "\n[OK] Sunstone tunnel closed.\n"; exit 0' INT

    ssh -N \
      -o ExitOnForwardFailure=yes \
      -o StrictHostKeyChecking=yes \
      -o UserKnownHostsFile="$LOCAL/known_hosts" \
      -o GlobalKnownHostsFile=/dev/null \
      -J "$SSH_TARGET" \
      -L "127.0.0.1:$SUNSTONE_LOCAL_PORT:127.0.0.1:2616" \
      "$VM_USERNAME@10.150.0.10"

    trap - INT
    ;;
  backup-state)
    check_deps; lock; backup_state ;;
  *) fail 'Use make help.' ;;
esac
