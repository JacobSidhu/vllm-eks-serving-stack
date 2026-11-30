// github's oidc provider already exists in the account (only one per url, and
// other projects use it) so just look it up. destroying this stack won't touch it
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

// trust = who can assume it, attached policies = what it can do.
// short sessions, and tagged so it's easy to find in access reviews
resource "aws_iam_role" "cluster_runner" {
  name                 = local.cluster_runner.role_name
  description          = local.cluster_runner.description
  assume_role_policy   = data.aws_iam_policy_document.cluster_runner_trust.json
  max_session_duration = local.cluster_runner.max_session_duration
  tags                 = local.cluster_runner.tags
}
