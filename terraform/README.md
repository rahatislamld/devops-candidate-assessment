# Terraform infrastructure - SSM deployment

This is the updated Terraform project for `rahatislamld/devops-candidate-assessment`.
It removes SSH access and uses GitHub-hosted Actions runners, GitHub OIDC, AWS
Systems Manager (SSM), ECR, an EC2 instance profile, and CloudWatch Logs.

## Architecture
- Region: `ap-southeast-1`
- EC2: Ubuntu 24.04, `t3.micro`
- ECR repository per environment; immutable image tags and scan-on-push
- EC2 IAM role: SSM managed-instance permissions, ECR pull, CloudWatch Logs
- GitHub IAM role: repository/branch-restricted OIDC, ECR push, SSM SendCommand
- No inbound SSH rule, no key pair, no SSH private key in GitHub
- Application port 8080 is configurable with `app_ingress_cidr`

## Prerequisites
Terraform >= 1.10, AWS CLI configured locally, and permission to create the
resources in this project. Review AWS pricing and your account's Free Tier
eligibility. This project has not been applied to an AWS account.

## 1. Bootstrap shared resources
The bootstrap creates the S3 state bucket and the account-wide GitHub OIDC
provider. The OIDC provider is created once and shared by staging and production.

```bash
cd bootstrap
cp terraform.tfvars.example terraform.tfvars
# Edit bucket_name to a globally unique name.
terraform init
terraform fmt -recursive
terraform validate
terraform plan
terraform apply
terraform output
```

Copy the output `github_oidc_provider_arn` for the environment configuration.

## 2. Configure staging and production
For each environment directory:

```bash
cd ../environments/staging
cp terraform.tfvars.example terraform.tfvars
```

Edit `backend.tf`: replace `REPLACE_WITH_BOOTSTRAP_BUCKET` with the bucket name
created in step 1. Edit `terraform.tfvars`: set the same bucket-independent
OIDC provider ARN from bootstrap, and choose an application ingress CIDR.
Set `app_ingress_cidr = "0.0.0.0/0"` only if you intentionally want the demo
API publicly reachable; otherwise use your public IP with `/32`.

Then run:

```bash
terraform init
terraform fmt -recursive
terraform validate
terraform plan
```

Review the plan before `terraform apply`. Repeat for production.

## 3. GitHub Actions configuration
The environment creates a GitHub IAM role trusted only by:
`repo:rahatislamld/devops-candidate-assessment:ref:refs/heads/main`

After applying, retrieve the output `github_actions_role_arn` from each
environment. Add GitHub Actions repository variables:
- `AWS_REGION` = `ap-southeast-1`
- `AWS_ROLE_ARN_STAGING` = staging `github_actions_role_arn`
- `AWS_ROLE_ARN_PRODUCTION` = production `github_actions_role_arn`
- `EC2_INSTANCE_ID_STAGING` = staging `instance_id`
- `EC2_INSTANCE_ID_PRODUCTION` = production `instance_id`
- `ECR_REPOSITORY_STAGING` = staging `ecr_repository_name`
- `ECR_REPOSITORY_PRODUCTION` = production `ecr_repository_name`

The workflow must set `permissions: id-token: write` and `contents: read`,
assume the matching role using GitHub OIDC, push an image to ECR, then call
SSM `SendCommand` with the target instance ID. The EC2 instance pulls from ECR
using its instance profile. Do not store AWS access keys or SSH keys in GitHub.

## 4. SSM deployment command concept
The workflow sends `AWS-RunShellScript` with commands that:
1. Log in to ECR using `aws ecr get-login-password`.
2. Pull the image URI tagged with the commit SHA.
3. Replace the running container.
4. Check `http://localhost:8080/health`.
5. If health check fails, restore the previously running image.

Implement the rollback logic in the workflow/deployment script and test it
carefully before using production.

## 5. Cleanup
Destroy production and staging first. Destroy bootstrap last, only after both
environment states are no longer needed. The S3 bucket is versioned; remove
its objects and versions before deleting it. ECR images may also need cleanup.

```bash
cd environments/production && terraform destroy
cd ../staging && terraform destroy
```
