# Copy to my.tfvars, fill in the lines marked REQUIRED, then run scripts/deploy.sh my.tfvars.
# Everything else is optional; every variable is described in variables.tf.

name   = "assistant"    # prefix of every resource; lower case, short
region = "eu-central-1" # must offer the Bedrock models below

# --- Release ---
# image_tag defaults to the release this repository version deploys. Set it only to run another.
# image_tag = "v0.5.1"

# --- Models (REQUIRED) ---
# Both must be enabled for your account in the Bedrock console, in this region.
# REQUIRED: a chat model or inference profile id that your account may use in this region. List them:
#   aws bedrock list-inference-profiles --region <region> --query 'inferenceProfileSummaries[].inferenceProfileId'
# A listed model can still be refused ("not available for this account"): try it in the Bedrock
# console playground first. Examples: eu.anthropic.claude-sonnet-4-6, eu.anthropic.claude-haiku-4-5-20251001-v1:0
bedrock_model        = ""
bedrock_prompt_cache = true # false for a model that rejects cache markers (Nova does)
# embedding_model   = "cohere.embed-multilingual-v3" # finds more across languages; the default is amazon.titan-embed-text-v2:0
# rerank_model       = "cohere.rerank-v3-5:0"

# --- Who the users are (REQUIRED) ---
# Your identity endpoint, which takes a user's token and answers who they are. Not needed with an
# OIDC provider: set AIA_IDENTITY_MODE and the issuer in extra_env instead.
identity_url = ""        # REQUIRED: https://...
admin_roles  = ["admin"] # roles that read document status and run privacy requests (erase, export)

# --- Access and address ---
# Who may reach the assistant, as IPv4 CIDRs. Opening it to everyone is a decision, so no default.
allowed_cidrs = ["0.0.0.0/0"] # REQUIRED: replace with your own ranges unless the assistant is public

# Without these the assistant is served at CloudFront's own https://<id>.cloudfront.net.
# public_hostname        = "assistant.example.com"
# public_certificate_arn = "arn:aws:acm:us-east-1:123456789012:certificate/..." # us-east-1 only

# Pages of your app that load the component straight from a browser (the iframe route needs none).
cors_origins = []

# --- Cost ---
budget_usd   = 250
budget_email = "" # REQUIRED

# --- Keep the data ---
# destroyable = true lets scripts/destroy.sh remove the database and documents with the rest. The
# default (false) protects the database and keeps a final snapshot.
destroyable = false
# kms_enabled = true # your own encryption key for all data; choose it at the first apply
# nat_gateway = true # tasks in private subnets, about 33 USD a month more
