# CI/CD

## Workflows
- `pr.yml` (pull requests to `main`): ruff, pytest with coverage (minimum 80%), hadolint, ShellCheck, image build, Trivy scan.
- `deploy.yml` (push to `main`): the same checks, then a multi-arch build, push to ECR, deploy through SSM, smoke test and rollback.

## Secrets and variables
No repository secrets are required. AWS access uses GitHub OIDC.
Set these under Settings > Secrets and variables > Actions > Variables.

| Variable | Value (from `terraform output` in production) |
|---|---|
| `AWS_REGION` | `ap-southeast-1` |
| `AWS_ROLE_ARN_PRODUCTION` | `github_actions_role_arn` |
| `ECR_REPOSITORY_PRODUCTION` | `ecr_repository_name` |
| `EC2_INSTANCE_ID_PRODUCTION` | `instance_id` |
| `HEALTH_PATH` | Optional. Defaults to `/health`; set a wrong path only to test rollback. |

## Tags
`sha-<commit>` and `v<VERSION>.<run number>`. ECR tags are immutable.

## Rollback
The image running before the deploy is restarted if the new one fails its health check. The workflow still ends as failed.

## Scan policy
The build fails on CRITICAL vulnerabilities that have a fix available (`ignore-unfixed: true`).
