# One variables file per deployment (see example.tfvars). Two values are secrets, and better given as
# TF_VAR_identity_client_secret and TF_VAR_usage_report_secret than written in the file.

variable "name" {
  description = "Prefix of every resource, and the value of the Project tag. Lower case, short."
  type        = string
  default     = "assistant"
}

variable "region" {
  description = "AWS region. It must offer the Bedrock models below."
  type        = string
}

variable "tags" {
  description = "Extra tags for every resource."
  type        = map(string)
  default     = {}
}

# ---------- Addresses and certificates ----------
# No DNS zone is managed here: the customer keeps DNS wherever it is, and creates the records of the
# `dns_records` output (scripts/up.sh prints them and waits for them).

variable "agent_hostname" {
  description = "For https between the services, the name the platform service reaches the agent service by, such as agent.assistant.example.com, in a domain the customer controls. Empty: plain http on the internal load balancer's own name, inside the VPC, and no domain is needed. Set it where the customer's policy requires encryption inside the VPC."
  type        = string
  default     = ""
}

variable "agent_certificate_arn" {
  description = "An issued ACM certificate in this region that covers agent_hostname, if the customer has one. Empty: a free ACM certificate is created and validated through DNS."
  type        = string
  default     = ""
  validation {
    condition     = var.agent_certificate_arn == "" || var.agent_hostname != ""
    error_message = "agent_certificate_arn needs agent_hostname."
  }
}

variable "public_hostname" {
  description = "The customer's public name for the assistant, such as assistant.example.com. Empty: CloudFront's own https://<id>.cloudfront.net."
  type        = string
  default     = ""
}

variable "public_certificate_arn" {
  description = "An issued ACM certificate in us-east-1 (where CloudFront takes them from) that covers public_hostname. Required with public_hostname."
  type        = string
  default     = ""
  validation {
    condition     = (var.public_hostname == "") == (var.public_certificate_arn == "")
    error_message = "Set public_hostname and public_certificate_arn together, or neither."
  }
  validation {
    condition     = var.public_certificate_arn == "" || can(regex("^arn:aws[a-z-]*:acm:us-east-1:", var.public_certificate_arn))
    error_message = "CloudFront takes certificates from us-east-1 only."
  }
}

variable "allowed_cidrs" {
  description = "Who may use the assistant, as IPv4 CIDRs, checked at CloudFront. No default, so opening it to the world is a decision: [\"0.0.0.0/0\"]. Restricted, the stack takes IPv4 viewers only. There is no WAF or rate limit; /embed and the web host's proxy are reachable without a token, and everything else needs one."
  type        = list(string)
  validation {
    condition     = alltrue([for c in var.allowed_cidrs : can(cidrnetmask(c))])
    error_message = "allowed_cidrs takes IPv4 CIDRs only, such as 203.0.113.0/24."
  }
}

variable "cloudfront_price_class" {
  description = "Which CloudFront edge locations serve the assistant. PriceClass_100 is North America and Europe."
  type        = string
  default     = "PriceClass_100"
}

# ---------- Images ----------

variable "image_tag" {
  description = "The release to run: one tag for all five images. This repository's tags match the image tags, so check out the tag you deploy."
  type        = string
  default     = "v0.5.1"
}

variable "services_enabled" {
  description = "False creates the infrastructure with no running tasks, so the database can be provisioned before the services start (scripts/up.sh does the steps)."
  type        = bool
  default     = true
}

# ---------- Network ----------

variable "nat_gateway" {
  description = "Put tasks in private subnets behind a NAT gateway (about 33 USD a month). False runs them in public subnets with public addresses, reachable only from the load balancers, which is cheaper."
  type        = bool
  default     = false
}

# ---------- Database ----------

variable "aurora_engine_version" {
  description = "Aurora PostgreSQL version. pgvector 0.8 (iterative index scans) needs 16.6 or later."
  type        = string
  default     = "16.14"
}

variable "aurora_min_acu" {
  description = "Smallest capacity of Aurora Serverless v2. 0 lets it pause when idle, with a cold start; the smallest always-on size is 0.5."
  type        = number
  default     = 0.5
}

variable "aurora_max_acu" {
  type    = number
  default = 2
}

variable "destroyable" {
  description = "True: terraform destroy removes everything, the database and the documents included, with no final snapshot. False keeps a final snapshot and protects the database. Use true for a trial deployment you will tear down."
  type        = bool
  default     = false
}

# ---------- Models ----------

variable "bedrock_model" {
  description = "Chat model or inference profile id, for example an eu.anthropic.* profile. Your account must have access to it in this region."
  type        = string
  validation {
    condition     = var.bedrock_model != ""
    error_message = "Set bedrock_model to a Bedrock model or inference profile your account has access to."
  }
}

variable "bedrock_prompt_cache" {
  description = "Whether that model caches prompt prefixes (Claude and Nova do)."
  type        = bool
  default     = true
}

variable "embedding_model" {
  description = "Bedrock embedding model of the document search. cohere.embed-multilingual-v3 finds more than the default, most of all across languages. An inference profile such as eu.cohere.embed-v4:0 works too. Changing it means indexing every document again."
  type        = string
  default     = "amazon.titan-embed-text-v2:0"
}

variable "rerank_model" {
  description = "Bedrock model that reorders what a document search finds, for example cohere.rerank-v3-5:0. Your account must have access to it in this region. Empty: no reranking."
  type        = string
  default     = ""
}

variable "picture_model" {
  description = "Bedrock model, or inference profile, that reads the scanned pages, photos and diagrams of PDFs while they are indexed. It must accept images (Claude and Nova Lite do). Each picture is one model call. Empty: they are not read."
  type        = string
  default     = ""
}

variable "bedrock_resource_arns" {
  description = "What the services may invoke. The default is every foundation model and inference profile of the account; narrow it to the models above."
  type        = list(string)
  default     = []
}

# ---------- Who the users are ----------

variable "identity_url" {
  description = "Your identity endpoint (https), described in https://ai-assistant-docs.launchpadstudio.net/latest/identity/. Leave empty when AIA_IDENTITY_MODE in extra_env names an OIDC mode."
  type        = string
  default     = ""
  validation {
    condition     = var.identity_url == "" || startswith(lower(var.identity_url), "https://")
    error_message = "identity_url must be https: the user's token is sent to it."
  }
}

variable "admin_roles" {
  description = "Roles that read document status and run the privacy jobs (erase, export)."
  type        = list(string)
}

variable "cors_origins" {
  description = "Your pages that call the platform API straight from a browser (the component installed into your page). Bare origins."
  type        = list(string)
  default     = []
}

# ---------- Configuration files, as JSON (Fargate has no file mounts) ----------

variable "tools_config_json" {
  description = "The content of the tools config file (https://ai-assistant-docs.launchpadstudio.net/latest/tools/). Empty: no tools."
  type        = string
  default     = ""
}

variable "hooks_config_json" {
  description = "The content of the hooks config file (https://ai-assistant-docs.launchpadstudio.net/latest/security/#hooks). Empty: no hooks."
  type        = string
  default     = ""
}

variable "guardrails_config_json" {
  description = "The content of the guardrails config file, such as {\"provider\": \"bedrock\", \"guardrail_id\": \"gr-...\", \"version\": \"1\", \"stages\": {\"input\": \"enforce\", \"output\": \"enforce\"}}. The guardrail is made in your account, in Amazon Bedrock. Empty: no guardrails."
  type        = string
  default     = ""
}

variable "retention_config_json" {
  description = "The content of the retention file (https://ai-assistant-docs.launchpadstudio.net/latest/security/#retention): how long chats, attachments and traces are kept, per tenant. Empty: nothing expires."
  type        = string
  default     = ""
}

variable "tenant_settings_config_json" {
  description = "The content of the tenant settings file (https://ai-assistant-docs.launchpadstudio.net/latest/security/#limits and https://ai-assistant-docs.launchpadstudio.net/latest/knowledge/#who-can-read-what): extra instructions, token caps and trace content, for all tenants and per tenant. Empty: the defaults. It travels as an ECS environment value (the task definition is limited to about 8 KB for all variables, and the text lands in Terraform state), so many tenants with long instructions will outgrow it; the way out is to read the file from S3 or Secrets Manager at start."
  type        = string
  default     = ""
}

variable "assistant_config_json" {
  description = "The content of the web host's config file (https://ai-assistant-docs.launchpadstudio.net/latest/embed/): theme and allowed origins of embedding pages. Empty: the defaults."
  type        = string
  default     = ""
}

variable "tool_internal_networks" {
  description = "CIDRs of your own servers that tools may reach. Never the VPC."
  type        = list(string)
  default     = []
}

variable "usage_report_url" {
  description = "Your webhook for usage reports (https://ai-assistant-docs.launchpadstudio.net/latest/security/#usage-reports). Empty: no usage-reporter task."
  type        = string
  default     = ""
}

variable "kms_enabled" {
  description = "Encrypt the database, documents, queue, secrets, and logs with a customer-managed key (rotated yearly) instead of the AWS-managed defaults. Costs about 1 USD a month plus requests."
  type        = bool
  default     = false
}

variable "image_registry" {
  description = "The registry path the five images (agent-service, platform-service, ingest-worker, usage-reporter, web-host) are pulled from. The default is the AWS Marketplace registry of the product: an active subscription in this AWS account lets the services pull from it."
  type        = string
  default     = "709825985650.dkr.ecr.us-east-1.amazonaws.com/launchpad-studio"
}

variable "marketplace_product_sku" {
  description = "The product code of the AWS Marketplace listing, the same for every buyer. The agent reads the license of your subscription (Standard, Business or Enterprise) from AWS License Manager with its task role, and refuses to start without one."
  type        = string
  default     = "bwj0ahsj59cvr3gctq7pv22dj"
}

variable "identity_client_id" {
  description = "The OAuth client id the assistant uses toward your identity server, with identity_client_secret: for OAuth client credentials (AIA_IDENTITY_TOKEN_URL in extra_env) or OIDC token introspection."
  type        = string
  default     = ""
}

variable "identity_client_secret" {
  description = "The OAuth client secret the assistant uses toward your identity server: for identity_url with OAuth client credentials, or OIDC token introspection. It goes to Secrets Manager and reaches the agent and platform services as AIA_SECRET_IDENTITY_CLIENT_SECRET. The other AIA_IDENTITY_* settings (mode, issuer, audience, claim names) are not secret: set them in extra_env, but leave AIA_IDENTITY_CLIENT_SECRET_REF alone (the secret is filled under its default name)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "usage_report_secret" {
  description = "The key that signs usage reports."
  type        = string
  default     = ""
  sensitive   = true
}

variable "extra_env" {
  description = "Further AIA_* settings for the Python services, such as AIA_USER_DAILY_HARD_TOKENS."
  type        = map(string)
  default     = {}
}

variable "sizes" {
  description = "CPU and memory per service (Fargate sizes), and how many tasks. Merged over the defaults."
  type        = map(object({ cpu = number, memory = number, count = number }))
  default     = {}
}

# ---------- Cost ----------

variable "budget_usd" {
  description = "Monthly budget, for the whole account and for the tagged stack. The stack's own floor is about 200 USD a month (see the README), so the default is that plus room for Bedrock. Alerts at 50 and 80 percent, and when the forecast passes the whole. A budget alerts and never stops anything: scripts/destroy.sh does."
  type        = number
  default     = 250
}

variable "budget_email" {
  description = "Who the budget alerts go to, and the alarm for documents that could not be indexed. Each address gets a confirmation mail from AWS that must be accepted."
  type        = string
  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+$", var.budget_email))
    error_message = "budget_email must be an email address."
  }
}
