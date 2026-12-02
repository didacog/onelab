#!/usr/bin/env bash
set -euo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
TOOLS="$ROOT/.tools/bin"
export PATH="$TOOLS:$PATH"
mkdir -p "$TOOLS"
TF_VERSION=1.17.2
OD="$ROOT/ansible/one-deploy"
UP="$OD/upstream"
fail() { printf '[x] %s\n' "$*" >&2; exit 1; }
log() { printf '[OK] %s\n' "$*"; }

# Install only missing system dependencies.
missing=()

require_command() {
    if ! command -v "$1" >/dev/null 2>&1; then
        missing+=("$2")
    fi
}

as_root() {
    if [[ $(id -u) == 0 ]]; then
        "$@"
    else
        sudo "$@"
    fi
}

case "$(uname -s)" in
    Darwin)
        OS=darwin

        require_command git git
        require_command curl curl
        require_command jq jq
        require_command virsh libvirt
        require_command rsync rsync

        if [[ -n "${missing[0]+yes}" ]]; then
            command -v brew >/dev/null ||
                fail 'Install Homebrew from https://brew.sh/ first.'

            printf '[!] Installing missing packages: %s\n' \
                "${missing[*]}"

            brew install "${missing[@]}"
        else
            log 'macOS system dependencies already satisfied.'
        fi
        ;;

    Linux)
        OS=linux

        if command -v apt-get >/dev/null; then
            require_command git git
            require_command curl curl
            require_command jq jq
            require_command unzip unzip
            require_command ssh openssh-client
            require_command virsh libvirt-clients
            require_command rsync rsync
            require_command make make

            if [[ ! -s /etc/ssl/certs/ca-certificates.crt ]]; then
                missing+=(ca-certificates)
            fi

            if [[ -n "${missing[0]+yes}" ]]; then
                printf '[!] Installing missing packages: %s\n' \
                    "${missing[*]}"

                as_root apt-get update
                as_root apt-get install -y "${missing[@]}"
            else
                log 'Linux system dependencies already satisfied.'
            fi

        elif command -v dnf >/dev/null; then
            require_command git git
            require_command curl curl
            require_command jq jq
            require_command unzip unzip
            require_command ssh openssh-clients
            require_command virsh libvirt-client
            require_command rsync rsync
            require_command make make

            if [[ ! -s /etc/pki/tls/certs/ca-bundle.crt ]]; then
                missing+=(ca-certificates)
            fi

            if [[ -n "${missing[0]+yes}" ]]; then
                printf '[!] Installing missing packages: %s\n' \
                    "${missing[*]}"

                as_root dnf install -y "${missing[@]}"
            else
                log 'Linux system dependencies already satisfied.'
            fi
        else
            fail 'Supported Linux package managers: apt and dnf.'
        fi
        ;;

    *)
        fail 'Only macOS and Linux controllers are supported.'
        ;;
esac

case "$(uname -m)" in
  x86_64|amd64) ARCH=amd64 ;;
  arm64|aarch64) ARCH=arm64 ;;
  *) fail 'Only amd64 and arm64 controllers are supported.' ;;
esac
for c in git curl jq unzip ssh virsh rsync; do command -v "$c" >/dev/null || fail "Missing $c"; done

# Prefer the exact qualified Terraform CLI; never upgrade the system CLI.
if ! command -v terraform >/dev/null || ! terraform version -json | jq -e --arg v "$TF_VERSION" '.terraform_version == $v' >/dev/null; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  zip="terraform_${TF_VERSION}_${OS}_${ARCH}.zip"
  base="https://releases.hashicorp.com/terraform/$TF_VERSION"
  curl -fsSL "$base/$zip" -o "$tmp/$zip"
  curl -fsSL "$base/terraform_${TF_VERSION}_SHA256SUMS" -o "$tmp/SHA256SUMS"
  (cd "$tmp"; awk -v file="$zip" '$2 == file { print }' SHA256SUMS > check; test "$(wc -l < check | tr -d ' ')" = 1
    if command -v sha256sum >/dev/null; then sha256sum -c check; else shasum -a 256 -c check; fi
    unzip -q "$zip" terraform)
  install -m 0755 "$tmp/terraform" "$TOOLS/terraform"
  rm -rf "$tmp"; trap - EXIT
fi
terraform version -json | jq -e --arg v "$TF_VERSION" '.terraform_version == $v' >/dev/null
log "Terraform $TF_VERSION"

if ! command -v uv >/dev/null; then
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  curl -fsSL https://astral.sh/uv/install.sh -o "$tmp/install.sh"
  UV_UNMANAGED_INSTALL="$TOOLS" sh "$tmp/install.sh"
  rm -rf "$tmp"; trap - EXIT
fi
uv --version

# The parent repository's gitlink, not the current upstream branch, is authoritative.
git submodule update --init --recursive -- ansible/one-deploy/upstream
[[ $(git -C "$UP" describe --tags --exact-match) == release-2.0.0 ]] || fail 'Unexpected OneDeploy release.'
[[ -z $(git -C "$UP" status --porcelain --untracked-files=no) ]] || fail 'OneDeploy tracked source is modified.'
[[ -f "$OD/requirements.lock" ]] || fail 'Missing qualified OneDeploy requirements.lock; capture it on the original controller first.'
grep -Eq '^ansible-core==2\.18\.[0-9]+$' "$OD/requirements.lock" || fail 'OneDeploy lock must pin the qualified Core 2.18 patch.'

# Keep the infrastructure community package and OneDeploy separate.
INF="$ROOT/.venv/infrastructure"
ONE="$ROOT/.venv/one-deploy"
mkdir -p "$ROOT/.venv"
[[ -x "$INF/bin/python" ]] || uv venv --python 3.15 "$INF"
[[ -x "$ONE/bin/python" ]] || uv venv --python 3.12 "$ONE"
"$INF/bin/python" -c 'import sys; assert sys.version_info[:2] == (3,15)'
"$ONE/bin/python" -c 'import sys; assert sys.version_info[:2] == (3,12)'
uv pip install --python "$INF/bin/python" 'ansible==15.0.0' 'ansible-core==2.22.0'
uv pip sync --python "$ONE/bin/python" "$OD/requirements.lock"
uv pip check --python "$INF/bin/python"
uv pip check --python "$ONE/bin/python"
# Validate collections in the dedicated OneDeploy collection path.
COLLECTIONS="$UP/ansible_collections"

collection_matches() {
    local namespace="$1"
    local name="$2"
    local version="$3"
    local manifest

    manifest="$COLLECTIONS/$namespace/$name/MANIFEST.json"

    [[ -f "$manifest" ]] || return 1

    jq -e \
        --arg namespace "$namespace" \
        --arg name "$name" \
        --arg version "$version" \
        '
        .collection_info.namespace == $namespace and
        .collection_info.name == $name and
        .collection_info.version == $version
        ' "$manifest" >/dev/null
}

collections_ready() {
    collection_matches ansible posix 2.2.2 &&
    collection_matches ansible utils 6.1.1 &&
    collection_matches community crypto 3.5.1 &&
    collection_matches community general 13.5.0 &&
    collection_matches community libvirt 2.4.0 &&
    collection_matches community library_inventory_filtering_v1 1.1.5
}

if collections_ready; then
    log 'OneDeploy collections already satisfy pinned versions.'
else
    printf '[!] Installing pinned OneDeploy collections.\n'

    (
        cd "$UP"

        "$ONE/bin/ansible-galaxy" collection install \
            --requirements-file packaging/collections.yml \
            --collections-path ./ansible_collections \
            --force
    )
fi

collections_ready ||
    fail 'OneDeploy collection version validation failed.'

[[ -f "$COLLECTIONS/opennebula/deploy/playbooks/main.yml" ]] ||
    fail 'OneDeploy collection link missing.'

log 'OneDeploy collection versions validated.'
terraform -chdir="$ROOT/terraform/infrastructure" init -input=false
log 'Controller dependencies ready.'
