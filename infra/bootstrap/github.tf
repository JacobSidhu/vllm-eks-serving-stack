// github side of the OIDC setup. the trust policy only accepts tokens from jobs
// running in this environment, and the environment only runs on main, so a
// branch or PR can't assume the runner role.

// my repo has github's immutable OIDC subject turned on, so tokens say
// repo:<owner>@<owner id>/<repo>@<repo id>:environment:<env> instead of the
// plain names. numeric ids don't come back if the repo or account is deleted
// and someone re-creates the same name, so that lookalike can't match.
// assumes the owner is a user account - an org would need github_organization.
// if immutable subjects get turned off in repo settings, this stops matching
data "github_user" "owner" {
  username = var.github_owner
}

data "github_repository" "this" {
  full_name = "${var.github_owner}/${var.github_repo}"
}

locals {
  github_oidc_subject = "repo:${var.github_owner}@${data.github_user.owner.id}/${var.github_repo}@${data.github_repository.this.repo_id}:environment:${local.github.environment}"
}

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

// everything the cluster CD workflow reads, as vars.<NAME> in jobs running in
// the environment above. none of these are secret: role ARNs are useless
// without passing their trust policies, and the rest are names and settings.
// EKS_ADMIN_ROLE_ARN is for the cluster stack's access entry; AWS_REGION so
// the workflow doesn't hardcode eu-west-2 (cd.yml doesn't read either yet)
locals {
  github_variables = {
    AWS_ROLE_ARN       = aws_iam_role.cluster_runner.arn
    TF_STATE_BUCKET    = local.project.cluster_state_bucket_name
    TF_STATE_KEY       = local.project.cluster_state_key
    ADMIN_CIDR         = var.admin_cidr
    EKS_ADMIN_ROLE_ARN = aws_iam_role.eks_cluster_admin_role.arn
    AWS_REGION         = local.aws.region
  }
}

resource "github_actions_environment_variable" "cluster" {
  for_each = local.github_variables

  repository    = var.github_repo
  environment   = github_repository_environment.cluster.environment
  variable_name = each.key
  value         = each.value
}

// secrets.AWS_ACCOUNT_ID - kept out of logs. note: terraform still stores the
// value in bootstrap state, so the state bucket has to stay private
resource "github_actions_environment_secret" "aws_account_id" {
  repository  = var.github_repo
  environment = github_repository_environment.cluster.environment
  secret_name = "AWS_ACCOUNT_ID"
  value       = var.account_id
}



output "cluster_runner_role_arn" {
  value = aws_iam_role.cluster_runner.arn
}

output "eks_cluster_admin_role_arn" {
  value = aws_iam_role.eks_cluster_admin_role.arn
}
