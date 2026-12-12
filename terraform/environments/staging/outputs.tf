output "instance_id" {
  value = module.environment.instance_id
}

output "instance_public_ip" {
  value = module.environment.instance_public_ip
}

output "ecr_repository_url" {
  value = module.environment.ecr_repository_url
}

output "ecr_repository_name" {
  value = module.environment.ecr_repository_name
}

output "cloudwatch_log_group" {
  value = module.environment.cloudwatch_log_group
}

output "github_actions_role_arn" {
  value = module.environment.github_actions_role_arn
}
