#!/usr/bin/env bash
# One shot: the state bucket (created if missing), terraform init, then up.sh. Safe to rerun.
# Run from the repository root with AWS credentials. Tear it down with destroy.sh.
#
#   scripts/deploy.sh <variables file> [state bucket]
#
# The bucket defaults to <name>-tfstate-<account id>, which is unique across AWS.
set -euo pipefail
vars=${1:?variables file}
bucket=${2:-}
tf=.

# Plain `key = "value"` lines of the variables file.
setting() { awk -F'"' -v k="$1" '$1 ~ "^"k"[ ]*=" {print $2; exit}' "$vars"; }

name=$(setting name) region=$(setting region)
if [ -z "$bucket" ]; then
  bucket="$name-tfstate-$(aws sts get-caller-identity --query Account --output text)"
fi

echo "== state bucket $bucket"
if aws s3api head-bucket --bucket "$bucket" 2>/dev/null; then
  echo "exists"
else
  scripts/create-state-bucket.sh "$bucket" "$region"
fi

echo "== terraform init"
terraform -chdir=$tf init -input=false -backend-config="bucket=$bucket" -backend-config="region=$region"

exec scripts/up.sh "$vars"
