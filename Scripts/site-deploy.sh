#!/usr/bin/env bash
# Builds the website and publishes it to the S3 bucket behind CloudFront (add-website D38).
# Run by the lead only, through make site-deploy; never by an agent or CI.
# AWS credentials come from the caller's environment; this script names no account, profile or key.
# Environment: TERRAFORM (the Terraform binary) and TERRAFORM_PINNED (the path make infra-check installs).
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

if [ -n "${HALO_BENCH_RESULTS:-}" ]; then
    echo "error: site-deploy requires the committed benchmark results; unset HALO_BENCH_RESULTS" >&2
    exit 1
fi

# 1. A deploy is always a commit: refuse any change, untracked files included.
if [ -n "$(git status --porcelain)" ]; then
    echo "error: site-deploy refuses a dirty tree; commit or remove these first:" >&2
    git status --short >&2
    exit 1
fi

# 2. The Terraform outputs; with the default TERRAFORM, install the pinned binary after its checksum.
: "${TERRAFORM:?set TERRAFORM (run through make site-deploy)}"
if [ "$TERRAFORM" = "${TERRAFORM_PINNED:-}" ]; then
    Scripts/install-terraform.sh
fi

output() {
    local value
    value="$(CHECKPOINT_DISABLE=1 "$TERRAFORM" -chdir=infra/website output -raw "$1" 2>/dev/null)" || value=""
    if [ -z "$value" ]; then
        echo "error: site-deploy needs the Terraform output $1; run terraform apply in infra/website first" >&2
        exit 1
    fi
    printf '%s' "$value"
}

bucket="$(output bucket_name)"
distribution_id="$(output distribution_id)"
domain="$(output distribution_domain)"

if ! command -v aws >/dev/null 2>&1; then
    echo "error: site-deploy needs the AWS CLI (aws) on PATH" >&2
    exit 1
fi

site_url="https://$domain/"

# 3. Build from the lock with the CloudFront origin as SITE_URL.
make --no-print-directory site-build SITE_URL="$site_url"
if ! cmp -s docs/benchmarks/results.json website/dist/benchmarks/results.json; then
    echo "error: built benchmark results differ from docs/benchmarks/results.json" >&2
    exit 1
fi

# 4. Hashed files first (they never change, so they cache for a year), then everything else, which
#    is revalidated on every request; files no longer built are deleted, except the hashed ones.
immutable="public,max-age=31536000,immutable"
aws s3 sync website/dist/_astro "s3://$bucket/_astro" --cache-control "$immutable"
aws s3 sync website/dist "s3://$bucket" --delete --exclude "_astro/*" --cache-control "no-cache"

# 5. Invalidate, wait until CloudFront serves the new HTML, then prune stale hashed files.
invalidation_id="$(aws cloudfront create-invalidation --distribution-id "$distribution_id" --paths "/*" \
    --query Invalidation.Id --output text)"
aws cloudfront wait invalidation-completed --distribution-id "$distribution_id" --id "$invalidation_id"
aws s3 sync website/dist/_astro "s3://$bucket/_astro" --delete --cache-control "$immutable"

# 6. The address.
echo "Deployed $site_url"
