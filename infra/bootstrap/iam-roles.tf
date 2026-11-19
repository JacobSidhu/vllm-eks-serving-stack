// Trust identifies who may assume this role; managed policies define its access.
// Keep sessions short and tag the role so it can be found during access reviews.
resource "aws_iam_role" "cluster_runner" {
  name                 = local.cluster_runner.role_name
  description          = local.cluster_runner.description
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = local.cluster_runner.max_session_duration
  tags                 = local.cluster_runner.tags
}
