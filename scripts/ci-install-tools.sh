#!/usr/bin/env bash
# Installs pinned, checksum-verified kind, kubectl and Helm (linux/amd64) for CI.
# Versions match the tooling verified locally (see README). Binaries go to ~/.local/bin.
set -euo pipefail

readonly KIND_VERSION="v0.33.0"
readonly KIND_SHA256="aee6151561422756b764a4ae28e7f44cda5af5a9eead3cc9985112b1de8d8e0d"
readonly KUBECTL_VERSION="v1.37.3"
readonly KUBECTL_SHA256="9a1b55af2795b25dd288dbef62387db9b5530087ab918d28c6ad067f2e3cb07c"
readonly HELM_VERSION="v4.3.3"
readonly HELM_SHA256="6cdf79e68da335e67f615c89c9ff090ff4733dbfef5ee8fd5f93ffbdd7460656"

readonly BIN="${HOME}/.local/bin"
readonly TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
mkdir -p "${BIN}"

fetch() { # <url> <sha256> <dest>
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 120 -o "$3" "$1"
  echo "$2  $3" | sha256sum -c - >/dev/null || { echo "Checksum mismatch for $1" >&2; exit 1; }
}

fetch "https://github.com/kubernetes-sigs/kind/releases/download/${KIND_VERSION}/kind-linux-amd64" "${KIND_SHA256}" "${TMP}/kind"
fetch "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" "${KUBECTL_SHA256}" "${TMP}/kubectl"
fetch "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" "${HELM_SHA256}" "${TMP}/helm.tgz"
tar -xzf "${TMP}/helm.tgz" -C "${TMP}" linux-amd64/helm
install -m 0755 "${TMP}/kind" "${TMP}/kubectl" "${TMP}/linux-amd64/helm" "${BIN}/"

[[ -z "${GITHUB_PATH:-}" ]] || echo "${BIN}" >> "${GITHUB_PATH}"
export PATH="${BIN}:${PATH}"
kind version; kubectl version --client; helm version --short
