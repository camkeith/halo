#!/usr/bin/env bash
# Installs the pinned Terraform into .tools/terraform-1.17.2 for make infra-check
# (add-website D30, D40). The archive's SHA-256 is checked on every run and the
# binary is re-extracted from the verified archive, so no unverified Terraform runs.
set -euo pipefail

TERRAFORM_VERSION="1.17.2"
TERRAFORM_URL="https://releases.hashicorp.com/terraform/1.17.2/terraform_1.17.2_darwin_arm64.zip"
TERRAFORM_SHA256="da0c7ef278a911347862758e7573a5907365e66485c2637cf5c217c5e227992e"

if [ "$(uname -sm)" != "Darwin arm64" ]; then
    echo "error: this installer fetches the darwin_arm64 build; elsewhere pass TERRAFORM=<path to Terraform $TERRAFORM_VERSION>" >&2
    exit 1
fi

root="$(git rev-parse --show-toplevel)"
tools="$root/.tools"
archive="$tools/terraform_${TERRAFORM_VERSION}_darwin_arm64.zip"
install_dir="$tools/terraform-$TERRAFORM_VERSION"

mkdir -p "$tools"

if [ ! -e "$archive" ]; then
    echo "Downloading Terraform $TERRAFORM_VERSION"
    curl -fsSL --proto =https --proto-redir =https -o "$archive.part" "$TERRAFORM_URL"
    mv "$archive.part" "$archive"
fi

actual="$(shasum -a 256 "$archive" | awk '{print $1}')"
if [ "$actual" != "$TERRAFORM_SHA256" ]; then
    echo "error: Terraform archive checksum mismatch" >&2
    echo "  expected: $TERRAFORM_SHA256" >&2
    echo "  actual:   $actual" >&2
    rm -rf "$archive" "$install_dir"
    exit 1
fi

rm -rf "$install_dir"
unzip -q "$archive" terraform -d "$install_dir"

if [ ! -x "$install_dir/terraform" ]; then
    echo "error: Terraform archive did not unpack to $install_dir/terraform" >&2
    exit 1
fi

echo "Terraform $TERRAFORM_VERSION installed at .tools/terraform-$TERRAFORM_VERSION/terraform"
