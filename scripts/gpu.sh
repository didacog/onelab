# Sourced by onelab.sh. All operations use the existing controller lock and SSH target.
gpu_configured() {
  jq -e 'any(.[]; length > 0)' <<< "$VM_PCI_HOST_DEVICES" >/dev/null
}

gpu_args() {
  GPU_ARGS=()
  if gpu_configured; then
    local selection node addresses pci
    selection=$(jq -ce '[to_entries[] | select(.value | length > 0)] | if length == 1 and (.[0].value | length == 4) then .[0] else error("GPU helper supports one four-function GPU on one node") end' <<< "$VM_PCI_HOST_DEVICES") || fail 'Unsupported GPU configuration.'
    node=$(jq -r '.key' <<< "$selection")
    addresses=$(jq -r '.value[] | ascii_downcase' <<< "$selection")
    GPU_ARGS=(--node "$node")
    while IFS= read -r pci; do
      [[ $pci =~ ^[0-9a-f]{4}:[0-9a-f]{2}:[01][0-9a-f]\.[0-7]$ ]] || fail 'Invalid PCI address.'
      GPU_ARGS+=("$pci")
    done <<< "$addresses"
  fi
}

gpu_sudo() {
  # SSH password prompting is disabled. A terminal allows normal sudo prompting.
  # Noninteractive use requires authorized passwordless sudo on the hypervisor.
  if [[ -t 0 ]]; then
    ssh -t -o BatchMode=yes "$SSH_TARGET" sudo "$@"
  else
    ssh -T -o BatchMode=yes "$SSH_TARGET" sudo -n "$@"
  fi
}

gpu_install() {
  local staging rc=0
  command -v scp >/dev/null || fail 'Missing scp.'
  staging=$(ssh -o BatchMode=yes "$SSH_TARGET" 'umask 077; mktemp /tmp/onelab-gpu.XXXXXXXX') || fail 'Remote staging failed.'
  [[ $staging =~ ^/tmp/onelab-gpu\.[a-zA-Z0-9]{8}$ ]] || fail 'Unexpected remote staging path.'
  if scp -q -o BatchMode=yes "$ROOT/scripts/onelab-gpu" "$SSH_TARGET:$staging"; then
    gpu_sudo flock -n /run/lock/onelab-gpu.lock install -o root -g root -m 0755 "$staging" /usr/local/sbin/onelab-gpu || rc=$?
  else
    rc=1
  fi
  ssh -o BatchMode=yes "$SSH_TARGET" rm -f -- "$staging" || fail 'Remote staging cleanup failed.'
  [[ $rc == 0 ]] || fail 'GPU utility installation failed.'
  log 'GPU utility installed on configured hypervisor.'
}

gpu_run() {
  local mode=$1
  gpu_args
  [[ $mode != vfio ]] || gpu_configured || fail 'Configure VM_PCI_HOST_DEVICES before switching to VFIO.'
  # Arguments contain only validated fixed mode, node and hexadecimal addresses.
  if [[ -n ${GPU_ARGS[0]+yes} ]]; then
    gpu_sudo /usr/local/sbin/onelab-gpu "$mode" "${GPU_ARGS[@]}"
  else
    gpu_sudo /usr/local/sbin/onelab-gpu "$mode"
  fi
}
