#!/usr/bin/env bash
# terraform for the bootstrap stack, run locally
# usage: ./infra/bootstrap/bootstrap.sh plan|apply|destroy [extra args]

set -euo pipefail

# default profile unless I've set one already
export AWS_PROFILE="${AWS_PROFILE:-bootstrap-runner}"

echo "checking aws login ($AWS_PROFILE)..."
if ! aws sts get-caller-identity >/dev/null 2>&1; then
  echo "not logged in. run: aws login --profile $AWS_PROFILE"
  exit 1
fi
# account id is checked by allowed_account_ids in the provider, not here

# provider 5.x can't read `aws login` sessions (see TROUBLESHOOTING.md),
# so pull temp keys out of the cli and hand them to terraform as env vars
creds="$(aws configure export-credentials --format env)"
eval "$creds"
unset AWS_PROFILE # use the keys only

# github provider (github.tf) reads GITHUB_TOKEN. use one I've exported
# (ideally a fine-grained token for just this repo), else my gh login
if [[ -z "${GITHUB_TOKEN:-}" ]]; then
  echo "checking github login..."
  if ! GITHUB_TOKEN="$(gh auth token 2>/dev/null)"; then
    echo "no github token. run: gh auth login (or export GITHUB_TOKEN)"
    exit 1
  fi
fi
export GITHUB_TOKEN

action="${1:-}"
case "$action" in
  plan | apply | destroy) ;;
  *)
    echo "usage: ./infra/bootstrap/bootstrap.sh plan|apply|destroy [extra args]"
    exit 1
    ;;
esac
shift # rest of "$@" goes straight to terraform

cd "$(dirname "$0")"

if [[ ! -f backend.hcl ]]; then
  echo "no backend.hcl - copy backend.hcl.example and fill it in"
  exit 1
fi

echo "terraform init..."
terraform init -backend-config=backend.hcl -input=false

# no -auto-approve, I want to type yes myself
echo "terraform $action..."
terraform "$action" "$@"
