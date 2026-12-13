module "environment" {
  source = "../../modules/environment"

  environment              = "production"
  aws_region               = var.aws_region
  instance_type            = var.instance_type
  app_ingress_cidr         = var.app_ingress_cidr
  github_repository        = var.github_repository
  github_branch            = var.github_branch
  github_oidc_provider_arn = var.github_oidc_provider_arn
  github_oidc_repo_subject = var.github_oidc_repo_subject
}
