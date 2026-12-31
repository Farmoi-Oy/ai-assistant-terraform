#!/usr/bin/env bash
# Brings the stack up from nothing, in the order it needs:
#   0. with agent_hostname only: the agent's certificate and DNS records, which the customer creates
#   1. the infrastructure, with no running tasks   2. the database   3. the services
# Run from the repository root with AWS credentials and an initialised Terraform (see the README).
#
#   scripts/up.sh <variables file>
set -euo pipefail
vars=${1:?variables file}
vars=$(cd "$(dirname "$vars")" && pwd)/$(basename "$vars")
tf=.

# Plain `key = "value"` lines of the variables file.
setting() { awk -F'"' -v k="$1" '$1 ~ "^"k"[ ]*=" {print $2; exit}' "$vars"; }
out() { terraform -chdir=$tf output -json "$1" | python3 -c "import json,sys; print(json.load(sys.stdin))"; }

echo "== preflight"
aws sts get-caller-identity --query Arn --output text
for tool in aws terraform python3; do
  command -v "$tool" >/dev/null || { echo "$tool is not installed." >&2; exit 1; }
done
# The embedding model must be usable in the region, or the first document fails an hour later, and
# so must the rerank model, or every search logs a warning and goes on without it.
# The chat model is not checked: it is usually an inference profile (global.*), which has no
# per-region availability to ask for. Needs the bedrock:GetFoundationModelAvailability permission.
for preflight_model in $(setting embedding_model) $(setting rerank_model); do
  if ! access=$(aws bedrock get-foundation-model-availability --region "$(setting region)" \
      --model-id "$preflight_model" --query agreementAvailability.status --output text 2>&1); then
    echo "Could not check Bedrock model $preflight_model (needs the" \
      "bedrock:GetFoundationModelAvailability permission, a current AWS CLI and a Bedrock region):" >&2
    echo "$access" >&2
    exit 1
  fi
  if [ "$access" != AVAILABLE ]; then
    echo "Bedrock model $preflight_model is not available to this account in $(setting region)" \
      "(status: $access). Enable it in the Bedrock console." >&2
    exit 1
  fi
done

# A resource's values from the state, by address (the targeted apply below updates no outputs).
state() { terraform -chdir=$tf show -json | python3 -c "
import json, sys
found = {}
def walk(module):
    for r in module.get('resources', []):
        found[r['address']] = r['values']
    for child in module.get('child_modules', []):
        walk(child)
walk(json.load(sys.stdin)['values']['root_module'])
$1"; }

# With agent_hostname, the services talk https on that name, whose certificate and DNS live at the
# customer's DNS provider. The internal listener needs an issued certificate, so create it and the
# internal load balancer first, print the records, and wait for the customer to create them.
agent=$(setting agent_hostname) region=$(setting region)
if [ -n "$agent" ]; then
  echo "== 0/3 the agent's certificate and DNS"
  terraform -chdir=$tf apply -auto-approve -var-file="$vars" -var services_enabled=false \
    -target=module.edge.aws_acm_certificate.agent -target=module.edge.aws_lb.internal
  internal=$(state "print(found['module.edge.aws_lb.internal']['dns_name'])")
  cert=$(setting agent_certificate_arn)
  if [ -z "$cert" ]; then
    cert=$(state "print(found['module.edge.aws_acm_certificate.agent[0]']['arn'])")
  fi
  echo "Create these records at the DNS provider of $agent (a validation record only for a new certificate):"
  state "
for o in found.get('module.edge.aws_acm_certificate.agent[0]', {}).get('domain_validation_options', []):
    print('  ' + '  '.join((o['resource_record_name'], o['resource_record_type'], o['resource_record_value'])))"
  echo "  $agent.  CNAME  $internal"
  status=$(aws acm describe-certificate --region "$region" --certificate-arn "$cert" --query Certificate.Status --output text)
  if [ "$status" != ISSUED ]; then
    echo "Waiting for the certificate ($status); rerun this script if the wait times out."
    aws acm wait certificate-validated --region "$region" --certificate-arn "$cert"
  fi
  # A CNAME, or an alias where the customer's DNS has them: either way the name must resolve to the
  # load balancer's addresses.
  addresses() { dig +short A "$1" | grep -E '^[0-9.]+$' | sort; }
  if command -v dig >/dev/null; then
    until [ -n "$(addresses "$agent")" ] && [ "$(addresses "$agent")" = "$(addresses "$internal")" ]; do
      echo "Waiting for $agent to point at $internal ..."
      sleep 30
    done
  else
    echo "dig is not installed, so the agent's name is not checked: create the record before using the stack." >&2
  fi
fi

echo "== 1/3 infrastructure"
terraform -chdir=$tf apply -auto-approve -var-file="$vars" -var services_enabled=false
region=$(out region)

echo "== 2/3 database: extension, roles, migrations"
prov=$(terraform -chdir=$tf output -json provision)
field() { echo "$prov" | python3 -c "import json,sys; d=json.load(sys.stdin); print($1)"; }
cluster=$(field "d['cluster']")
public_ip=$(field "'ENABLED' if d['assign_public_ip'] else 'DISABLED'")
task=$(aws ecs run-task --region "$region" --cluster "$cluster" --launch-type FARGATE \
  --task-definition "$(field "d['task_definition']")" \
  --network-configuration "awsvpcConfiguration={subnets=[$(field "','.join(d['subnets'])")],securityGroups=[$(field "d['security_group']")],assignPublicIp=$public_ip}" \
  --query 'tasks[0].taskArn' --output text)
aws ecs wait tasks-stopped --region "$region" --cluster "$cluster" --tasks "$task"
code=$(aws ecs describe-tasks --region "$region" --cluster "$cluster" --tasks "$task" \
  --query 'tasks[0].containers[0].exitCode' --output text)
if [ "$code" != 0 ]; then
  echo "The provisioning task failed (exit code $code). Its log is the log group /$(out name)/provision." >&2
  exit 1
fi

echo "== 3/3 services"
terraform -chdir=$tf apply -auto-approve -var-file="$vars"
# Tell ECS to start the services afresh, so a rerun picks up changed settings and secrets.
for service in $(terraform -chdir=$tf output -json services | python3 -c "import json,sys; print(*json.load(sys.stdin))"); do
  aws ecs update-service --region "$region" --cluster "$cluster" --service "$service" \
    --force-new-deployment --query 'service.serviceName' --output text >/dev/null
done

terraform -chdir=$tf output -raw url; echo
terraform -chdir=$tf output dns_records
cat <<MSG

This stack costs about 7 USD a day while it exists, running or not (two load balancers, Fargate,
Aurora, public addresses), plus Bedrock usage. A budget emails you; it does not stop anything.
When you are done:  scripts/destroy.sh $vars
MSG
