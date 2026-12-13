terraform {
  backend "s3" {
    bucket       = "devops-assessment-tfstate-943138168289-ap-southeast-1"
    key          = "devops-assessment/staging/terraform.tfstate"
    region       = "ap-southeast-1"
    encrypt      = true
    use_lockfile = true
  }
}