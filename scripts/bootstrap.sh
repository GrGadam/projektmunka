#!/usr/bin/env bash
# Installs the pinned CLI tools into .tools/bin (no root, idempotent).
# Versions can be overridden: K3D_VERSION=... KUBECTL_VERSION=... TERRAFORM_VERSION=... ./scripts/bootstrap.sh
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BIN="$ROOT/.tools/bin"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$BIN"

K3D_VERSION=${K3D_VERSION:-v5.9.0}
KUBECTL_VERSION=${KUBECTL_VERSION:-v1.37.4}
TERRAFORM_VERSION=${TERRAFORM_VERSION:-1.17.3}

die() { echo "error: $*" >&2; exit 1; }
have() { [ -x "$BIN/$1" ]; }

OS=$(uname -s | tr '[:upper:]' '[:lower:]')
case "$(uname -m)" in
  x86_64 | amd64) ARCH=amd64 ;;
  arm64 | aarch64) ARCH=arm64 ;;
  *) die "unsupported architecture: $(uname -m)" ;;
esac

if command -v sha256sum >/dev/null; then
  sha256() { sha256sum -c - >/dev/null; }
else
  sha256() { shasum -a 256 -c - >/dev/null; }
fi

verify_sum() { # <file> <checksums-url> <asset-name>
  local want
  want=$(curl -fsSL "$2" | awk -v n="$3" '$2 == n || $2 ~ ("/" n "$") {print $1; exit}')
  [ -n "$want" ] || die "no checksum for $3 in $2"
  printf '%s  %s\n' "$want" "$1" | sha256 || die "checksum mismatch: $3"
}

install_k3d() {
  local asset="k3d-$OS-$ARCH" url="https://github.com/k3d-io/k3d/releases/download/$K3D_VERSION"
  curl -fsSL -o "$TMP/$asset" "$url/$asset"
  verify_sum "$TMP/$asset" "$url/checksums.txt" "$asset"
  install -m 0755 "$TMP/$asset" "$BIN/k3d"
}

install_kubectl() {
  local url="https://dl.k8s.io/release/$KUBECTL_VERSION/bin/$OS/$ARCH"
  curl -fsSL -o "$TMP/kubectl" "$url/kubectl"
  local want
  want=$(curl -fsSL "$url/kubectl.sha256")
  printf '%s  %s\n' "$want" "$TMP/kubectl" | sha256 || die "checksum mismatch: kubectl"
  install -m 0755 "$TMP/kubectl" "$BIN/kubectl"
}

install_terraform() {
  local file="terraform_${TERRAFORM_VERSION}_${OS}_${ARCH}.zip"
  local base="https://releases.hashicorp.com/terraform/$TERRAFORM_VERSION"
  curl -fsSL -o "$TMP/$file" "$base/$file"
  verify_sum "$TMP/$file" "$base/terraform_${TERRAFORM_VERSION}_SHA256SUMS" "$file"
  python3 -m zipfile -e "$TMP/$file" "$TMP/tf"
  install -m 0755 "$TMP/tf/terraform" "$BIN/terraform"
}

command -v python3 >/dev/null || die "python3 is required (tests + terraform zip)"
if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 12) else 1)'; then
  die "python3 >= 3.12 required (found $(python3 -V 2>&1)). macOS: brew install python@3.12"
fi
command -v curl >/dev/null || die "curl is required to download the tools"

echo "bootstrap: $OS/$ARCH -> $BIN"
have k3d || install_k3d
have kubectl || install_kubectl
have terraform || install_terraform

"$BIN/k3d" version | head -1
"$BIN/kubectl" version --client | head -1
"$BIN/terraform" version | head -1
python3 --version

# docker is the one dependency we cannot install without root.
status=0
if ! command -v docker >/dev/null; then
  echo "MISSING docker: https://docs.docker.com/engine/install/" >&2
  status=1
elif ! docker info >/dev/null 2>&1; then
  echo "docker daemon not reachable: start Docker, or add $(id -un) to the docker group" >&2
  status=1
fi
if [ "$status" -ne 0 ]; then
  echo "make up will not work until docker is usable" >&2
fi
if ! make --version 2>/dev/null | head -1 | grep -q 'GNU Make'; then
  echo "NOTE: the Makefile needs GNU make. macOS: brew install make, then run 'gmake'." >&2
fi
exit "$status"
