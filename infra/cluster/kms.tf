// KMS key for envelope encryption of Kubernetes Secrets (eks.tf).
// created by the runner: kms:CreateKey needs the Project request tag, which
// default_tags supplies. default key policy (account root), so IAM policies
// decide who can use it - see the KMS risk in SECURITY.md.
// 30-day deletion window: a destroyed cluster leaves the key pending deletion
// for 30 days (cancellable); a recreated cluster gets a new key.
resource "aws_kms_key" "kms" {
  description             = "KMS key for EKS cluster secrets"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}