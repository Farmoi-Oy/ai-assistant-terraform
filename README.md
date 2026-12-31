# Launchpad Studio AI Assistant: Terraform stack for AWS

Deploys the [Launchpad Studio AI Assistant](https://ai-assistant-docs.launchpadstudio.net/latest/) from the AWS Marketplace into your own AWS account. It creates everything the assistant runs on and starts the container images from your subscription. Your users' questions, your documents and the answers stay in your account.

## What it creates

| Piece | Purpose |
| --- | --- |
| CloudFront, one public and one internal load balancer | The https address, and the private hop to the agent service |
| ECS Fargate services | `platform-service` (the API), `agent-service`, `web-host` (chat and embed pages), `ingest-worker`, and an optional `usage-reporter` |
| Aurora Serverless v2 (PostgreSQL, pgvector) | Chats, history, document passages |
| S3, SQS | Documents and attachments; indexing events, with a dead-letter queue and an email alarm |
| Secrets Manager, KMS (optional) | Database credentials; an encryption key of your own |
| Budgets | Monthly cost alerts (they alert, they never stop anything) |

Each service has its own IAM role with only what it uses. No access keys exist anywhere. The agent reads your subscription's tier from AWS License Manager. The stack calls nothing of ours.

## Before you start

1. **Subscribe** to the product on AWS Marketplace in the AWS account you deploy to.
2. **Bedrock model access.** In the Bedrock console of your region, enable a chat model and an embedding model (default `amazon.titan-embed-text-v2:0`; `cohere.embed-multilingual-v3` finds more across languages). Models sold through the Marketplace, such as Claude, need Marketplace permissions once. Changing the embedding model later means indexing every document again.
3. **An identity endpoint.** The assistant never has its own login: your app passes the user's token, and your endpoint tells the assistant who that is. See [Identity](https://ai-assistant-docs.launchpadstudio.net/latest/identity/). With an OIDC provider you need no endpoint.
4. **Tools:** Terraform 1.10 or later, the AWS CLI, Python 3. `dig` is used if you set `agent_hostname`.
5. **Permissions.** The deploying identity creates VPC, ECS, RDS, S3, SQS, SNS, ACM, CloudFront, load balancer, IAM, KMS, Secrets Manager, CloudWatch and Budgets resources, runs one ECS task, and calls `bedrock:GetFoundationModelAvailability`. An administrator role in a dedicated account is the simple way.
6. **A domain and certificate are optional.** Without them the assistant is served at `https://<id>.cloudfront.net` and the services talk plain http inside the VPC. For your own name set `public_hostname` and an issued ACM certificate in `us-east-1` (`public_certificate_arn`). For https inside the VPC as well, set `agent_hostname` (a name in a domain you control); the script prints the DNS records to create and waits for them.

## Deploy

```sh
git clone https://github.com/Farmoi-Oy/ai-assistant-terraform
cd ai-assistant-terraform
git checkout <commit>        # the commit named in the Marketplace listing's usage instructions
cp example.tfvars my.tfvars  # fill in the lines marked REQUIRED
scripts/deploy.sh my.tfvars
```

`deploy.sh` creates the state bucket (`<name>-tfstate-<account id>`) if it is missing, runs `terraform init`, and then `scripts/up.sh`: infrastructure with no running tasks, then the database (extension, roles, migrations, as one ECS task), then the services. Re-running is safe. It prints the public URL when it is done; point your embedding at it.

Terraform's state holds the database passwords in plain text. The state bucket is private, versioned and encrypted: treat access to it as access to the database.

## Cost

About 7 USD a day (200 USD a month) while the stack exists, before Bedrock. An estimate from list prices, not a bill.

| Always on | Per month, USD |
| --- | --- |
| Two load balancers | ~40 |
| Fargate (agent 1 vCPU / 2 GB, platform and ingest 0.5 / 1, web 0.25 / 0.5) | ~90 |
| Aurora Serverless v2 at 0.5 ACU | ~44 |
| ~7 public IPv4 addresses | ~25 |
| Secrets, logs, CloudFront at low traffic | ~5 |

A NAT gateway (`nat_gateway = true`) adds about 33. Bedrock is billed per token on top. `budget_usd` and `budget_email` set two monthly budgets: one for the whole account (it sees Bedrock) and one for resources tagged `Project=<name>` (it needs the `Project` cost allocation tag activated in Billing and shows up a day later).

## Configure

`variables.tf` describes every variable. The ones you will touch:

- `bedrock_model`, `embedding_model`, optional `rerank_model` and `picture_model`.
- `identity_url`, or `AIA_IDENTITY_*` in `extra_env` for OIDC, plus `identity_client_id` and `identity_client_secret` where the mode needs a client.
- `allowed_cidrs`: who may reach the assistant. No default, because opening it to everyone is your decision. There is no WAF or rate limit, and `/embed` and the web host's proxy answer without a token.
- `tools_config_json`, `tenant_settings_config_json`, `hooks_config_json`, `retention_config_json`, `guardrails_config_json`: the configuration files as JSON. See [Tools](https://ai-assistant-docs.launchpadstudio.net/latest/tools/), [Knowledge](https://ai-assistant-docs.launchpadstudio.net/latest/knowledge/) and [Security](https://ai-assistant-docs.launchpadstudio.net/latest/security/).
- `kms_enabled`: one customer-managed key for all data. Choose it at the first apply: an Aurora cluster's key cannot change later.
- `sizes`, `aurora_min_acu`, `aurora_max_acu`, `nat_gateway`.
- `extra_env`: any other `AIA_*` setting, such as the user token caps.

The license is not a variable: the agent reads your subscription's tier (Standard, Business or Enterprise) from AWS License Manager at start and every 15 minutes, so a renewal or upgrade shows within minutes. Without an active subscription in the account, the agent does not start.

## Upgrade

Check out the commit the listing names for the new release (it sets `image_tag`) and run `scripts/deploy.sh my.tfvars` again. The database migration runs as a task before the services restart. For a production stack take an Aurora snapshot first. Keep the stack and the images in step: use the commit the listing names for that release.

## Remove

```sh
scripts/destroy.sh my.tfvars
```

It refuses a stack with `destroyable = false`, which protects the database and keeps a final snapshot. Set `destroyable = true`, apply once (`scripts/up.sh my.tfvars`), and run it again only if the data really is to go. It destroys the stack, then looks up what still bills (Aurora, load balancers, NAT gateways, addresses, network interfaces, CloudFront, KMS aliases, secrets) and asks the tagging API for anything still tagged `Project=<name>`; it fails if something is left. The state bucket is not part of the stack and stays.

## What is not tested yet

The code passes `terraform fmt` and `terraform validate`. A complete deployment of this stack from the Marketplace images is not yet recorded as passing, so expect to find rough edges and please report them. Specifically unverified: `terraform apply` against a real account (quotas, names, IAM), pulling the Marketplace images from regions other than `us-east-1`, that Aurora grants `BYPASSRLS` to the migration role, the License Manager check against a live subscription, and the first `destroy.sh` run leaving nothing behind.

## License

The Terraform code in this repository is under the [Apache License 2.0](LICENSE), Copyright 2026 Farmoi Oy. The assistant itself, the container images, is licensed under the AWS Marketplace end user license agreement of the listing.

## Layout

```
main.tf, variables.tf, outputs.tf, versions.tf   the stack
modules/                                         network, data, edge, services, kms, budget
scripts/                                         deploy, up, destroy, create-state-bucket
example.tfvars                                   a variables file to copy
```
