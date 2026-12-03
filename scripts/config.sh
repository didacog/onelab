#!/usr/bin/env bash
# Sourced by the lifecycle wrapper; .env is trusted local Bash configuration.
# Explicit shell environment values take precedence (including empty values).
load_config() {
  local key i
  local keys=(VMHOST VMHOST_USER VM_USERNAME VM_SSH_PUBLIC_KEY_FILE
    VMHOST_STORAGE_PATH VMHOST_STORAGE_MOUNT SUNSTONE_LOCAL_PORT
    VM_PCI_HOST_DEVICES
    ONEADMIN_PASSWORD ONELAB_VAULT_FILE ANSIBLE_VAULT_PASSWORD_FILE)
  local saved_keys=() saved_values=()
  for key in "${keys[@]}"; do
    if declare -p "$key" >/dev/null 2>&1; then
      saved_keys+=("$key")
      saved_values+=("${!key}")
    fi
  done
  if [[ -f "$ROOT/.env" ]]; then
    # shellcheck source=/dev/null
    source "$ROOT/.env"
  fi
  if [[ -n "${saved_keys[0]+yes}" ]]; then
    for ((i=0; i<${#saved_keys[@]}; i++)); do
      printf -v "${saved_keys[$i]}" '%s' "${saved_values[$i]}"
    done
  fi
  # These credentials are exported only to the processes that need them.
  export -n ONEADMIN_PASSWORD ANSIBLE_VAULT_PASSWORD_FILE
  VMHOST=${VMHOST:-}
  VMHOST_USER=${VMHOST_USER:-}
  VM_USERNAME=${VM_USERNAME:-ubuntu}
  VM_SSH_PUBLIC_KEY_FILE=${VM_SSH_PUBLIC_KEY_FILE:-$HOME/.ssh/id_ed25519.pub}
  VMHOST_STORAGE_PATH=${VMHOST_STORAGE_PATH:-/var/lib/libvirt/images/onelab}
  VMHOST_STORAGE_MOUNT=${VMHOST_STORAGE_MOUNT:-/}
  SUNSTONE_LOCAL_PORT=${SUNSTONE_LOCAL_PORT:-2616}
  VM_PCI_HOST_DEVICES=${VM_PCI_HOST_DEVICES:-'{}'}
  ONEADMIN_PASSWORD=${ONEADMIN_PASSWORD:-}
  ONELAB_VAULT_FILE=${ONELAB_VAULT_FILE:-$ROOT/.onelab/vault.yml}
  ANSIBLE_VAULT_PASSWORD_FILE=${ANSIBLE_VAULT_PASSWORD_FILE:-}

  # DNS names, IPv4 addresses and SSH aliases only. Put other endpoints in ~/.ssh/config.
  [[ "$VMHOST" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]] || fail 'Set VMHOST to a hostname, IPv4 address or SSH alias in .env.'
  [[ -z "$VMHOST_USER" || "$VMHOST_USER" =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ ]] || fail 'Invalid VMHOST_USER.'
  [[ "$VM_USERNAME" =~ ^[a-z_][a-z0-9_-]*$ && "$VM_USERNAME" != root && "$VM_USERNAME" != oneadmin ]] || fail 'Invalid or reserved VM_USERNAME.'
  for key in VMHOST_STORAGE_PATH VMHOST_STORAGE_MOUNT; do
    local path=${!key}
    [[ "$path" =~ ^/[a-zA-Z0-9_./-]*$ && "$path/" != *'/../'* && "$path/" != *'/./'* && "$path" != *'//'* ]] || fail "Invalid $key; use an absolute canonical path without spaces."
    [[ "$path" == / || "$path" != */ ]] || fail "Remove the trailing slash from $key."
  done
  [[ "$VMHOST_STORAGE_PATH" != / && "$VMHOST_STORAGE_PATH" != "$VMHOST_STORAGE_MOUNT" && "$VMHOST_STORAGE_PATH" == "${VMHOST_STORAGE_MOUNT%/}/"* ]] || fail 'The pool directory must be below the configured storage mount.'
  [[ "$SUNSTONE_LOCAL_PORT" =~ ^[1-9][0-9]{0,4}$ ]] && (( SUNSTONE_LOCAL_PORT <= 65535 )) || fail 'Invalid SUNSTONE_LOCAL_PORT.'
  # Local paths are expanded in .env; no eval or implicit tilde expansion.
  for key in VM_SSH_PUBLIC_KEY_FILE ONELAB_VAULT_FILE ANSIBLE_VAULT_PASSWORD_FILE; do
    [[ -z "${!key}" || "${!key}" == /* ]] || fail "$key must be an absolute local path."
  done
  SSH_TARGET=${VMHOST_USER:+$VMHOST_USER@}$VMHOST
  URI="qemu+ssh://$SSH_TARGET/system"
  TF_URI="qemu+sshcmd://$SSH_TARGET/system"
  VAULT=$ONELAB_VAULT_FILE
}

prepare_terraform_env() {
  local key
  # The wrapper owns all Terraform inputs. No alternate CLI flags or variable files.
  while IFS= read -r key; do
    case "$key" in
      TF_VAR_*|TF_CLI_ARGS|TF_CLI_ARGS_*|TF_DATA_DIR|TF_WORKSPACE)
        [[ -z "${!key}" ]] || fail "Unset $key before using this wrapper."
        ;;
    esac
  done < <(compgen -v)
  local file
  for file in "$TF"/terraform.tfvars "$TF"/terraform.tfvars.json "$TF"/*.auto.tfvars "$TF"/*.auto.tfvars.json; do
    [[ ! -e "$file" ]] || fail "Unsupported Terraform variable file: $file"
  done
  # Validate optional PCI assignments before exporting Terraform inputs.
  command -v jq >/dev/null || fail 'Missing jq; run make deps.'

  jq -es '
    length == 1 and
    (.[0] |
      type == "object" and
      all(to_entries[];
        (.key == "one-kvm01" or .key == "one-kvm02") and
        (.value |
          type == "array" and
          all(.[];
            type == "string" and
            test("^[0-9a-fA-F]{4}:[0-9a-fA-F]{2}:[01][0-9a-fA-F]\\.[0-7]$")
          )
        )
      ) and
      ([.[][] | ascii_downcase] | length == (unique | length))
    )
  ' <<< "$VM_PCI_HOST_DEVICES" >/dev/null ||
    fail 'Invalid VM_PCI_HOST_DEVICES: expected unique PCI addresses assigned to KVM compute nodes.'
  export TF_VAR_libvirt_uri="$TF_URI"
  export TF_VAR_pool_path="$VMHOST_STORAGE_PATH"
  export TF_VAR_vm_user="$VM_USERNAME"
  export TF_VAR_ssh_public_key_path="$VM_SSH_PUBLIC_KEY_FILE"
  export TF_VAR_ssh_jump="$SSH_TARGET"
  export TF_VAR_pci_host_devices="$VM_PCI_HOST_DEVICES"
}
