# The ECS cluster, one Fargate service per image, the task roles and the provisioning task.
#
# agent-service, platform-service and web-host sit behind the load balancers. ingest-worker,
# usage-reporter (optional) run beside them. Every service
# connects to the database as its own role; its URL is a secret ECS hands to the task, and no key
# is configured anywhere: a task reaches S3, SQS and Bedrock with its own role.

variable "name" { type = string }
variable "region" { type = string }
variable "image_tag" { type = string }
variable "enabled" { type = bool }
variable "subnet_ids" { type = list(string) }
variable "assign_public_ip" { type = bool }
variable "service_sg_ids" { type = map(string) }
variable "target_group_arns" { type = map(string) }
variable "database_secret_arns" { type = map(string) }
variable "bucket_name" { type = string }
variable "bucket_arn" { type = string }
variable "queue_name" { type = string }
variable "queue_arn" { type = string }
variable "agent_url" { type = string }
variable "bedrock_resource_arns" { type = list(string) }
variable "bedrock_model" { type = string }
variable "kms_key_arn" {
  description = "The customer-managed key the stack is encrypted with. Null: the AWS-managed defaults."
  type        = string
  default     = null
}
variable "image_registry" {
  description = "The registry path the images are pulled from, without the image name."
  type        = string
}
variable "guardrail_id" {
  description = "The one guardrail the agent may apply (ApplyGuardrail). Empty: none."
  type        = string
  default     = ""
}
variable "embedding_model" { type = string }
variable "rerank_model" { type = string }
variable "picture_model" { type = string }
variable "app_env" {
  description = "Settings every Python service reads (AIA_*)."
  type        = map(string)
}
variable "platform_env" {
  type = map(string)
}
variable "agent_env" {
  type = map(string)
}
variable "web_env" {
  type = map(string)
}
variable "identity_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}
variable "usage_report_url" { type = string }
variable "usage_report_secret" {
  type      = string
  sensitive = true
}
variable "sizes" {
  type = map(object({ cpu = number, memory = number, count = number }))
}

data "aws_caller_identity" "current" {}

locals {
  account  = data.aws_caller_identity.current.account_id
  reporter = var.usage_report_url != ""
  # Only whether a secret was given is read from the sensitive value, never the value itself.
  identity_client = nonsensitive(var.identity_client_secret != "")

  size_defaults = {
    agent    = { cpu = 1024, memory = 2048, count = 1 }
    platform = { cpu = 512, memory = 1024, count = 1 }
    web      = { cpu = 256, memory = 512, count = 1 }
    ingest   = { cpu = 512, memory = 1024, count = 1 }
    reporter = { cpu = 256, memory = 512, count = 1 }
  }
  size = merge(local.size_defaults, var.sizes)

  # key -> image repository, command, role of the database it uses (null: none), load balancer
  # target (null: none), port, settings and whether it runs at all.
  all_services = {
    agent = {
      repo = "agent-service", command = null, db_role = "agent_rw", port = 8000, lb = "agent"
      env  = merge(var.app_env, var.agent_env), enabled = true
    }
    platform = {
      repo = "platform-service", command = null, db_role = "platform_rw", port = 8000, lb = "platform"
      env  = merge(var.app_env, var.platform_env), enabled = true
    }
    web = {
      repo = "web-host", command = null, db_role = null, port = 3000, lb = "web"
      env  = var.web_env, enabled = true
    }
    ingest = {
      repo = "ingest-worker", command = ["run", "aia_ingest_worker.__main__:main"], db_role = "ingest_rw"
      port = null, lb = null, env = var.app_env, enabled = true
    }
    reporter = {
      repo = "usage-reporter", command = ["run", "aia_usage_reporter.__main__:main"], db_role = "reporter_rw"
      port = null, lb = null
      env  = merge(var.app_env, { AIA_USAGE_REPORT_URL = var.usage_report_url }), enabled = local.reporter
    }
  }
  services = { for k, v in local.all_services : k => v if v.enabled }
}

# ---------- Images ----------

# ---------- Cluster and logs ----------

resource "aws_ecs_cluster" "this" {
  name = var.name
}

resource "aws_cloudwatch_log_group" "this" {
  for_each          = toset(concat(keys(local.services), ["provision"]))
  name              = "/${var.name}/${each.key}"
  retention_in_days = 14
  kms_key_id        = var.kms_key_arn
}

# ---------- Roles ----------

data "aws_iam_policy_document" "ecs_tasks" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# An execution role starts one task: pulls its image, writes its logs, reads its own secrets and
# no others. The provisioning task is the only one that reads the admin and owner URLs.
resource "aws_iam_role" "execution" {
  for_each           = toset(concat(keys(local.services), ["provision"]))
  name               = "${var.name}-${each.key}-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  for_each   = aws_iam_role.execution
  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_secretsmanager_secret" "usage_report" {
  count                   = local.reporter ? 1 : 0
  name                    = "${var.name}/usage-report-secret"
  kms_key_id              = var.kms_key_arn
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "usage_report" {
  count         = local.reporter ? 1 : 0
  secret_id     = aws_secretsmanager_secret.usage_report[0].id
  secret_string = var.usage_report_secret
}

# The OAuth client secret the assistant uses toward your identity server (identity modes
# that need one). The services that verify users read it as AIA_SECRET_IDENTITY_CLIENT_SECRET.
resource "aws_secretsmanager_secret" "identity_client" {
  count                   = local.identity_client ? 1 : 0
  name                    = "${var.name}/identity-client-secret"
  kms_key_id              = var.kms_key_arn
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "identity_client" {
  count         = local.identity_client ? 1 : 0
  secret_id     = aws_secretsmanager_secret.identity_client[0].id
  secret_string = var.identity_client_secret
}

locals {
  verifies_users = toset(["agent", "platform"])
  execution_secrets = merge(
    { for k, v in local.services : k => concat(
      v.db_role == null ? [] : [var.database_secret_arns[v.db_role]],
      k == "reporter" ? aws_secretsmanager_secret.usage_report[*].arn : [],
      contains(local.verifies_users, k) ? aws_secretsmanager_secret.identity_client[*].arn : []
    ) },
    { provision = values(var.database_secret_arns) }
  )
}

resource "aws_iam_role_policy" "execution_secrets" {
  for_each = { for k, arns in local.execution_secrets : k => arns if length(arns) > 0 }
  role     = aws_iam_role.execution[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = each.value
      }], var.kms_key_arn == null ? [] : [{
      Effect   = "Allow"
      Action   = ["kms:Decrypt"]
      Resource = [var.kms_key_arn]
    }])
  })
}

# A task role is what the running code can do. Each service gets only what it uses.
resource "aws_iam_role" "task" {
  for_each           = toset(keys(local.services))
  name               = "${var.name}-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks.json
}

locals {
  # With a customer-managed key, a service that reads or writes the bucket or the queue needs the
  # key too: the platform service signs uploads and sends to the queue (encrypting), the ingest
  # worker reads both (decrypting) and sends jobs. The agent touches neither.
  kms_statements = {
    platform = var.kms_key_arn == null ? [] : [{
      Effect   = "Allow"
      Action   = ["kms:GenerateDataKey", "kms:Decrypt"]
      Resource = [var.kms_key_arn]
    }]
    ingest = var.kms_key_arn == null ? [] : [{
      Effect   = "Allow"
      Action   = ["kms:GenerateDataKey", "kms:Decrypt"]
      Resource = [var.kms_key_arn]
    }]
  }

  # A cross-region inference profile ("eu.anthropic...") is its own ARN in this account, backed by
  # the foundation model in any region of its group. Each service may invoke only the models it
  # uses: the agent the chat model and the embedding model (it embeds the question), the ingest worker the
  # embedding model and the one that reads pictures.
  chat_base = replace(var.bedrock_model, "/^(us|eu|apac|jp|au|us-gov|global)\\./", "")
  chat_arns = length(var.bedrock_resource_arns) > 0 ? var.bedrock_resource_arns : [
    "arn:aws:bedrock:${var.region}:${local.account}:inference-profile/${var.bedrock_model}",
    "arn:aws:bedrock:*::foundation-model/${local.chat_base}",
  ]
  # An embedding model is named by its own id, or like the chat model by a profile (Cohere Embed v4).
  embedding_base = replace(var.embedding_model, "/^(us|eu|apac|jp|au|us-gov|global)\\./", "")
  embedding_arns = length(var.bedrock_resource_arns) > 0 ? var.bedrock_resource_arns : (
    local.embedding_base == var.embedding_model ? [
      "arn:aws:bedrock:${var.region}::foundation-model/${var.embedding_model}",
      ] : [
      "arn:aws:bedrock:${var.region}:${local.account}:inference-profile/${var.embedding_model}",
      "arn:aws:bedrock:*::foundation-model/${local.embedding_base}",
    ]
  )
  # The agent alone reranks. With bedrock_resource_arns set, that list has to include the model.
  rerank_arns = var.rerank_model == "" || length(var.bedrock_resource_arns) > 0 ? [] : [
    "arn:aws:bedrock:${var.region}::foundation-model/${var.rerank_model}",
  ]

  # The ingest worker alone reads pictures, with a chat model named by its id or by a profile.
  picture_base = replace(var.picture_model, "/^(us|eu|apac|jp|au|us-gov|global)\\./", "")
  picture_arns = var.picture_model == "" ? [] : length(var.bedrock_resource_arns) > 0 ? var.bedrock_resource_arns : [
    "arn:aws:bedrock:${var.region}:${local.account}:inference-profile/${var.picture_model}",
    "arn:aws:bedrock:*::foundation-model/${local.picture_base}",
  ]

  task_policies = {
    agent = concat([
      {
        Effect   = "Allow"
        Action   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
        Resource = local.chat_arns
      },
      {
        # The agent embeds the user's question for the knowledge search, and reranks what it finds.
        Effect   = "Allow"
        Action   = ["bedrock:InvokeModel"]
        Resource = concat(local.embedding_arns, local.rerank_arns)
      },
      {
        # The AWS Marketplace license (contract pricing, read through AWS License Manager).
        Effect = "Allow"
        Action = [
          "license-manager:CheckoutLicense", "license-manager:GetLicense", "license-manager:CheckInLicense",
          "license-manager:ExtendLicenseConsumption", "license-manager:ListReceivedLicenses",
          "aws-marketplace:RegisterUsage",
        ]
        Resource = ["*"]
      },
      ], var.guardrail_id != "" ? [
      {
        # Guardrails are made and configured in the customer's account; the agent only applies the one it is configured with.
        Effect   = "Allow"
        Action   = ["bedrock:ApplyGuardrail"]
        Resource = ["arn:aws:bedrock:${var.region}:${local.account}:guardrail/${var.guardrail_id}"]
      },
    ] : [])
    platform = concat(local.kms_statements["platform"], [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = ["${var.bucket_arn}/*"]
      },
      {
        # Without it S3 answers 403 for a missing key, and a missing upload would look forbidden.
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [var.bucket_arn]
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:SendMessage", "sqs:GetQueueUrl"]
        Resource = [var.queue_arn]
      },
    ])
    ingest = concat(local.kms_statements["ingest"], [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = ["${var.bucket_arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = [var.bucket_arn]
      },
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:SendMessage", "sqs:GetQueueUrl"]
        Resource = [var.queue_arn]
      },
      {
        Effect   = "Allow"
        Action   = ["bedrock:InvokeModel"]
        Resource = local.embedding_arns
      },
      ], var.picture_model == "" ? [] : [
      {
        Effect   = "Allow"
        Action   = ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"]
        Resource = local.picture_arns
      },
    ])
  }
}

resource "aws_iam_role_policy" "task" {
  for_each = { for k, v in local.task_policies : k => v if contains(keys(local.services), k) }
  role     = aws_iam_role.task[each.key].id
  policy   = jsonencode({ Version = "2012-10-17", Statement = each.value })
}

# ---------- Tasks and services ----------

locals {
  image = {
    for k in ["agent-service", "platform-service", "ingest-worker", "usage-reporter", "web-host"] :
    k => "${var.image_registry}/${k}:${var.image_tag}"
  }

  # The platform service and the agent also embed or call models; both read the same settings.
  db_secret = { for k, v in local.services : k => v.db_role == null ? [] : [
    { name = "AIA_DATABASE_URL", valueFrom = var.database_secret_arns[v.db_role] }
  ] }
}

resource "aws_ecs_task_definition" "this" {
  for_each                 = local.services
  family                   = "${var.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = local.size[each.key].cpu
  memory                   = local.size[each.key].memory
  execution_role_arn       = aws_iam_role.execution[each.key].arn
  task_role_arn            = aws_iam_role.task[each.key].arn

  runtime_platform {
    cpu_architecture        = "X86_64"
    operating_system_family = "LINUX"
  }

  container_definitions = jsonencode([merge(
    {
      name        = each.key
      image       = local.image[each.value.repo]
      essential   = true
      environment = [for k, v in merge(each.value.env, { AIA_VERSION = var.image_tag }) : { name = k, value = v }]
      secrets = concat(
        local.db_secret[each.key],
        each.key == "reporter" ? [{ name = "AIA_SECRET_USAGE_REPORT", valueFrom = aws_secretsmanager_secret.usage_report[0].arn }] : [],
        contains(local.verifies_users, each.key) ? [for arn in aws_secretsmanager_secret.identity_client[*].arn : { name = "AIA_SECRET_IDENTITY_CLIENT_SECRET", valueFrom = arn }] : []
      )
      logConfiguration = {
        logDriver = "awslogs"
        options = {
          awslogs-group         = aws_cloudwatch_log_group.this[each.key].name
          awslogs-region        = var.region
          awslogs-stream-prefix = each.key
        }
      }
    },
    each.value.command == null ? {} : { command = each.value.command },
    each.value.port == null ? {} : { portMappings = [{ containerPort = each.value.port, protocol = "tcp" }] }
  )])
}

resource "aws_ecs_service" "this" {
  for_each        = local.services
  name            = each.key
  cluster         = aws_ecs_cluster.this.id
  task_definition = aws_ecs_task_definition.this[each.key].arn
  desired_count   = var.enabled ? local.size[each.key].count : 0
  launch_type     = "FARGATE"

  health_check_grace_period_seconds = each.value.lb == null ? null : 60

  network_configuration {
    subnets          = var.subnet_ids
    security_groups  = [var.service_sg_ids[each.key]]
    assign_public_ip = var.assign_public_ip
  }

  dynamic "load_balancer" {
    for_each = each.value.lb == null ? [] : [each.value.lb]
    content {
      target_group_arn = var.target_group_arns[load_balancer.value]
      container_name   = each.key
      container_port   = each.value.port
    }
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }
}

# ---------- The one-off task that sets the database up ----------
# Creates the extension and the roles, then migrates (aia_adapters_postgres.provision). Run it
# once per release, before the services start: scripts/up.sh does.

resource "aws_ecs_task_definition" "provision" {
  family                   = "${var.name}-provision"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 512
  memory                   = 1024
  execution_role_arn       = aws_iam_role.execution["provision"].arn

  container_definitions = jsonencode([{
    name      = "provision"
    image     = local.image["platform-service"]
    essential = true
    command   = ["run", "aia_adapters_postgres.provision:cli"]
    secrets = concat(
      [{ name = "AIA_PROVISION_ADMIN_URL", valueFrom = var.database_secret_arns["admin"] }],
      [for role in ["aia_owner", "agent_rw", "platform_rw", "ingest_rw", "reporter_rw"] :
      { name = "AIA_DATABASE_URL_${upper(role)}", valueFrom = var.database_secret_arns[role] }]
    )
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.this["provision"].name
        awslogs-region        = var.region
        awslogs-stream-prefix = "provision"
      }
    }
  }])
}

output "cluster_name" { value = aws_ecs_cluster.this.name }
output "provision_task_definition" { value = aws_ecs_task_definition.provision.family }
output "provision_subnets" { value = var.subnet_ids }
output "provision_security_group" { value = var.service_sg_ids["provision"] }
output "provision_assign_public_ip" { value = var.assign_public_ip }
output "service_names" { value = keys(local.services) }
