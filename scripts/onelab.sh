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
VAULT="$OD/group_vars/all/vault.yml"
URI='qemu+ssh://vmhost/system'
mkdir -p "$LOCAL" "$LOCAL/backups"
chmod 700 "$LOCAL" "$LOCAL/backups"
log() { printf '[OK] %s\n' "$*"; }
fail() { printf '[x] %s\n' "$*" >&2; exit 1; }
tf() { terraform -chdir="$TF" "$@"; }
vir() { LC_ALL=C virsh -c "$URI" "$@"; }
lock() {
  mkdir "$LOCAL/operation.lock" 2>/dev/null || fail 'Another operation is running, or a stale .onelab/operation.lock exists.'
  trap 'rmdir "$LOCAL/operation.lock"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}
check_deps() {
  for c in terraform jq virsh ssh; do command -v "$c" >/dev/null || fail "Missing $c; run make deps"; done
  [[ -x "$INF/ansible-playbook" && -x "$ONE/ansible-playbook" ]] || fail 'Run make deps first.'
  "$INF/python" -c 'import ansible.release; assert ansible.release.__version__ == "2.22.0"'
  "$ONE/python" -c 'import ansible.release; assert ansible.release.__version__.startswith("2.18.")'
  [[ -f "$OD/upstream/ansible_collections/opennebula/deploy/playbooks/main.yml" ]] || fail 'OneDeploy collection unavailable; run make deps.'
}
check_vault() {
  [[ -s "$VAULT" ]] || fail 'Missing encrypted credentials; run make vault.'
  [[ $(head -n 1 "$VAULT") == '$ANSIBLE_VAULT;'* ]] || fail 'Vault file is not encrypted.'
}
check_host() {
  # Reject environment overrides that could redirect Terraform away from its local state.
  [[ -z ${TF_DATA_DIR:-} && -z ${TF_CLI_ARGS:-} && -z ${TF_CLI_ARGS_plan:-} && -z ${TF_CLI_ARGS_apply:-} ]] || fail 'Unset Terraform CLI/data-directory overrides before using this wrapper.'
  [[ $(tf workspace show) == default ]] || fail 'Only the existing default local Terraform workspace is supported.'
  ssh -o BatchMode=yes -o ConnectTimeout=10 vmhost true
  vir list --all >/dev/null
  ssh -o BatchMode=yes vmhost 'test -c /dev/kvm && test "$(cat /sys/module/kvm_intel/parameters/nested)" = Y && mountpoint -q /var/lib/libvirt/images && test -d /var/lib/libvirt/images/onelab' || fail 'vmhost: check KVM, nested virtualization, storage mount and pool directory.'
  [[ -s "$HOME/.ssh/id_ed25519.pub" ]] || fail 'Missing default SSH public key ~/.ssh/id_ed25519.pub.'
}
# This wrapper deliberately supports the existing fixed vmhost topology, not arbitrary tfvars.
check_state() {
  local resources='' addr name actual
  if [[ -f "$STATE" ]]; then
    resources=$(tf state list)
  fi
  local domains networks pools volumes tracked pool_info
  domains=$(vir list --all --name)
  networks=$(vir net-list --all --name)
  pools=$(vir pool-list --all --name)
  for name in one-fe01 one-kvm01 one-kvm02 one-storage01 one-ops01; do
    addr="module.nodes[\"$name\"].libvirt_domain.vm"
    if grep -Fxq "$name" <<< "$domains" && ! grep -Fxq "$addr" <<< "$resources"; then
      fail "Untracked existing domain $name; restore the original state or reconcile manually."
    fi
  done
  for name in mgmt storage workload; do
    addr="libvirt_network.lab[\"$name\"]"
    if grep -Fxq "onelab-$name" <<< "$networks" && ! grep -Fxq "$addr" <<< "$resources"; then
      fail "Untracked existing network onelab-$name; restore the original state."
    fi
  done
  if grep -Fxq onelab <<< "$pools"; then
    grep -Fxq libvirt_pool.lab <<< "$resources" || fail 'Existing onelab pool is not tracked; restore original Terraform state.'
    actual=$(vir pool-dumpxml onelab | "$INF/python" -c 'import sys,xml.etree.ElementTree as E; print(E.parse(sys.stdin).findtext("target/path"))')
    [[ "$actual" == /var/lib/libvirt/images/onelab ]] || fail 'Unexpected onelab pool path.'
    # Refuse untracked volumes in the dedicated lab pool, not just domain collisions.
    pool_info=$(vir pool-info onelab)
    if grep -Eq '^State:[[:space:]]+running' <<< "$pool_info"; then
      volumes=$(vir vol-list onelab --details)
      tracked=$(tf show -json)
      while IFS= read -r name; do
        [[ -n "$name" ]] || continue
        actual=$(jq -r --arg n "$name" '[.values.root_module | recurse(.child_modules[]?) | .resources[]? | select(.type == "libvirt_volume" and .values.name == $n)] | length' <<< "$tracked")
        [[ "$actual" == 1 ]] || fail "Untracked volume $name in onelab pool; reconcile before continuing."
      done < <(awk 'NR > 2 && NF {print $1}' <<< "$volumes")
    else
      fail 'The tracked onelab pool is not active; inspect its state before continuing.'
    fi
  else
    ssh -o BatchMode=yes vmhost 'entries=$(ls -A /var/lib/libvirt/images/onelab) && test -z "$entries"' || fail 'Pool directory contains untracked files.'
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
configure() {
  local inventory="$ANS/inventory/lab.generated.yml" tmp
  mkdir -p "$ANS/inventory"
  tf output -json nodes > "$LOCAL/nodes.json"
  tmp=$(mktemp "$ANS/inventory/.lab-generated.XXXXXX")
  tf output -raw ansible_inventory > "$tmp" || { rm -f "$tmp"; fail 'Inventory generation failed.'; }
  printf '\n' >> "$tmp"
  mv "$tmp" "$inventory"
  # The committed OneDeploy inventory is fixed; reject address drift from Terraform.
  "$INF/python" - "$inventory" "$OD/inventory.yml" <<'PY'
import sys,yaml
infra, one = [yaml.safe_load(open(p)) for p in sys.argv[1:]]
for src,dst in [('frontend','frontend'),('kvm','node')]:
    a=infra['all']['children'][src]['hosts']; b=one[dst]['hosts']
    assert {k:v['ansible_host'] for k,v in a.items()} == {k:v['ansible_host'] for k,v in b.items()}, f'OneDeploy inventory drift: {dst}'
assert set(infra['all']['children']) == {'frontend','kvm','storage','ops'}
for k in ['ansible_user','ansible_ssh_common_args','ansible_python_interpreter']:
    assert infra['all']['vars'][k] == one['all']['vars'][k], f'Inventory drift: {k}'
PY
  "$INF/python" "$ROOT/scripts/guest-keys.py" "$LOCAL/nodes.json" "$LOCAL/known_hosts"
  ssh_options
  (cd "$ANS"; export ANSIBLE_CONFIG="$ANS/ansible.cfg"; "$INF/ansible" all -b -m command -a 'cloud-init status --wait --long')
  infra playbooks/common.yml
  infra playbooks/hosts.yml
  # Existing role validates the inventory-selected disk, size and signatures before formatting.
  infra playbooks/storage.yml -e '{"lab_nfs_allow_format":true}'
  infra playbooks/storage-clients.yml
  infra playbooks/workload-network.yml
  (cd "$OD"; export ANSIBLE_CONFIG="$OD/ansible.cfg"; "$ONE/ansible-playbook" opennebula.deploy.main --ask-vault-pass)
}
plan_guard() {
  local plan=$1 mode=$2
  # Confirm the real provider target in the saved plan before any apply.
  tf show -json "$plan" | jq -e '
    .variables.libvirt_uri.value == "qemu+sshcmd://vmhost/system" and
    .variables.pool_name.value == "onelab" and
    .variables.pool_path.value == "/var/lib/libvirt/images/onelab" and
    .variables.vm_user.value == "username"' >/dev/null || fail 'Plan inputs differ from the supported vmhost topology; not applied.'
  if [[ "$mode" == deploy ]]; then
    tf show -json "$plan" | jq -e 'all(.resource_changes[]?; (.change.actions | index("delete")) == null)' >/dev/null || fail 'Deploy would delete/replace resources. Review manually; not applied.'
  else
    tf show -json "$plan" | jq -e 'all(.resource_changes[]?; .change.actions == ["no-op"] or .change.actions == ["read"] or (.change.actions == ["delete"] and (.address | test("^(module\\.nodes\\[|libvirt_network\\.lab\\[)"))))' >/dev/null || fail 'Destroy plan contains an unexpected resource or action; not applied.'
  fi
}
case "${1:-help}" in
  check)
    check_deps; check_vault; check_host; check_state
    tf validate
    (cd "$OD"; export ANSIBLE_CONFIG="$OD/ansible.cfg"; "$ONE/ansible-playbook" opennebula.deploy.main --ask-vault-pass --syntax-check)
    log 'Read-only checks passed.' ;;
  vault)
    check_deps
    [[ ! -e "$VAULT" ]] || fail 'Vault already exists; use ansible-vault edit with the OneDeploy environment.'
    mkdir -p "$(dirname "$VAULT")"
    printf '%s\n' 'In the editor enter YAML: one_pass: "YOUR_CHOSEN_PASSWORD". Use a separate Vault encryption password.'
    "$ONE/ansible-vault" create "$VAULT"
    check_vault ;;
  deploy)
    lock; check_deps; check_vault; check_host; check_state; backup_state
    tf validate
    # Verify Vault unlock and OneDeploy syntax before creating infrastructure.
    (cd "$OD"; export ANSIBLE_CONFIG="$OD/ansible.cfg"; "$ONE/ansible-playbook" opennebula.deploy.main --ask-vault-pass --syntax-check)
    plan="$LOCAL/deploy.tfplan"
    tf plan -input=false -out="$plan"
    plan_guard "$plan" deploy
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
    rm -f "$plan" "$LOCAL/known_hosts" "$LOCAL/nodes.json" "$ANS/inventory/lab.generated.yml"
    backup_state
    log 'Lab removed; retained pool/base image remain in Terraform state.' ;;
  keys)
    lock; check_deps; check_host; check_state
    [[ -s "$STATE" ]] || fail 'No Terraform state available.'
    tf output -json nodes > "$LOCAL/nodes.json"
    "$INF/python" "$ROOT/scripts/guest-keys.py" "$LOCAL/nodes.json" "$LOCAL/known_hosts"
    log 'Guest SSH key file refreshed; personal known_hosts unchanged.' ;;
  status)
    check_deps
    tf state list
    vir list --all
    vir net-list --all
    if [[ -s "$LOCAL/known_hosts" ]]; then
      ssh -J vmhost -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$LOCAL/known_hosts" -o GlobalKnownHostsFile=/dev/null username@10.150.0.10 'sudo -iu oneadmin onehost list && sudo -iu oneadmin onedatastore list && sudo -iu oneadmin onevm list'
    else
      printf '[!] Guest host key file absent; cloud CLI status not checked.\n'
    fi ;;
  ui)
    [[ -s "$LOCAL/known_hosts" ]] ||
      fail 'Run make keys for an existing lab, or make deploy for a new lab.'

    printf '%s\n' \
      'Open http://localhost:2616 in your browser. Ctrl-C closes the tunnel.'

    trap 'printf "\n[OK] Sunstone tunnel closed.\n"; exit 0' INT

    ssh -N \
      -o ExitOnForwardFailure=yes \
      -o StrictHostKeyChecking=yes \
      -o UserKnownHostsFile="$LOCAL/known_hosts" \
      -o GlobalKnownHostsFile=/dev/null \
      -J vmhost \
      -L 127.0.0.1:2616:127.0.0.1:2616 \
      username@10.150.0.10

    trap - INT
    ;;
  backup-state)
    check_deps; lock; backup_state ;;
  *) fail 'Use make help.' ;;
esac
