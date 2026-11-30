// github side of the OIDC setup. the trust policy only accepts tokens from jobs
// running in this environment, and the environment only runs on main, so a
// branch or PR can't assume the runner role.

resource "github_repository_environment" "cluster" {
  repository  = var.github_repo
  environment = local.github.environment

  // only branches matching the policy below can deploy to this environment
  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }
}

resource "github_repository_environment_deployment_policy" "cluster_main" {
  repository     = var.github_repo
  environment    = github_repository_environment.cluster.environment
  branch_pattern = local.github.branch
}

// role ARN for workflows: vars.AWS_ROLE_ARN in jobs with environment: cluster.
// a variable, not a secret - it's useless without passing the trust policy
resource "github_actions_environment_variable" "aws_role_arn" {
  repository    = var.github_repo
  environment   = github_repository_environment.cluster.environment
  variable_name = "AWS_ROLE_ARN"
  value         = aws_iam_role.cluster_runner.arn
}

output "cluster_runner_role_arn" {
  value = aws_iam_role.cluster_runner.arn
}
