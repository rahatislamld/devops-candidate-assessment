variable "aws_region" {
  type    = string
  default = "ap-southeast-1"
}

variable "instance_type" {
  type    = string
  default = "t3.micro"
}

variable "app_ingress_cidr" {
  type        = string
  description = "CIDR allowed to access port 8080, e.g. your.public.ip/32."
}

variable "github_repository" {
  type    = string
  default = "rahatislamld/devops-candidate-assessment"
}

variable "github_branch" {
  type    = string
  default = "main"
}

variable "github_oidc_provider_arn" {
  type        = string
  description = "Copy this from bootstrap output."
}

variable "github_oidc_repo_subject" {
  type        = string
  default     = ""
  description = "OWNER@OWNER_ID/REPO@REPO_ID for repositories using immutable OIDC subjects."
}
