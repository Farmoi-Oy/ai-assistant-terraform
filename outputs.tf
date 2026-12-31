output "url" {
  description = "Where the assistant is served (the web host, /embed for iframes; the platform API under /api)."
  value       = local.public_url
}

output "dns_records" {
  description = "What to create at your DNS provider: the certificate's validation record, the agent's name and the public name."
  value       = module.edge.dns_records
}

output "cluster" {
  value = module.services.cluster_name
}

output "provision" {
  description = "What scripts/up.sh passes to `aws ecs run-task` to set the database up."
  value = {
    cluster          = module.services.cluster_name
    task_definition  = module.services.provision_task_definition
    subnets          = module.services.provision_subnets
    security_group   = module.services.provision_security_group
    assign_public_ip = module.services.provision_assign_public_ip
  }
}

output "services" {
  description = "The ECS services of the stack, which up.sh restarts."
  value       = module.services.service_names
}

# What the scripts read back (from the state, so they need no variables file and no console).
output "name" { value = var.name }
output "region" { value = var.region }
output "image_tag" { value = var.image_tag }
output "destroyable" { value = var.destroyable }
output "budget_usd" { value = var.budget_usd }
