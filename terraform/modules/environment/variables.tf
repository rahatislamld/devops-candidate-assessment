variable "environment" {
  type = string
}

variable "aws_region" {
  type = string
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "app_ingress_cidr" {
  type        = string
  description = "CIDR allowed to access the application on TCP port 8080."
}

variable "github_repository" {
  type        = string
  description = "GitHub owner/repository."
}

variable "github_branch" {
  type    = string
  default = "main"
}

variable "github_oidc_provider_arn" {
  type        = string
  description = "OIDC provider ARN created once by the bootstrap configuration."
}

variable "github_oidc_repo_subject" {
  type        = string
  default     = ""
  description = "OWNER@OWNER_ID/REPO@REPO_ID for repositories using immutable OIDC subjects."
}
