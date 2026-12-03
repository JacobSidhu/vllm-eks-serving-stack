// repository for the gateway image (Phase 7). name has to start with
// vllm-eks-serving-stack or the runner's ECR policy (bootstrap) won't match.
//
// no force_delete: destroying the cluster stack fails while the repo still
// has images. that's on purpose for now - images shouldn't vanish with a
// routine destroy. if the repo moves to bootstrap later this goes with it.
resource "aws_ecr_repository" "this" {
  name = local.project.ecr_repo_name

  // a pushed tag can't be overwritten, so a deployed tag always means the
  // same image. new builds need a new tag (e.g. the git SHA). Trivy AWS-0031
  image_tag_mutability = "IMMUTABLE"

  // basic scan on every push. findings show in ECR, nothing blocks on them
  // yet. Trivy AWS-0030
  image_scanning_configuration {
    scan_on_push = true
  }

  // encryption: ECR default AES256. a KMS key would need extra KMS
  // permissions on the runner, not worth it for a dev repo
}
