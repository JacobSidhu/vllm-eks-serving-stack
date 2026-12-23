# vLLM on EKS: serving stack

This repository is the start of a Terraform-managed EKS serving stack for vLLM.
The code checked in today covers **bootstrap IAM**: the role used to run the
cluster stack and the policies attached to it. The cluster stack has its address
network (VPC, subnets, NAT, public and private routing), an ECR repository,
the EKS control plane with KMS-encrypted Secrets and an admin access entry,
and one CPU node group. Part of it was applied once and destroyed; the rest
has not been applied. A GPU node group, model serving, monitoring and load
tests are planned work.

## Start here

- [Bootstrap setup](infra/bootstrap/README.md) explains the inputs, AWS login and state setup.
- [Cluster stack](infra/cluster/README.md) describes the network plan and what is built so far.
- [Security notes](SECURITY.md) explain the permission restrictions, scan results and remaining risks.
- [Troubleshooting log](TROUBLESHOOTING.md) records problems encountered during setup.
- [Contributor and agent guidance](AGENTS.md) describes the checks expected before committing.

## What the bootstrap creates

One cluster runner role trusts one named IAM user in the current AWS account.
Nine managed policies cover state, networking, security groups, node setup,
ECR, EKS, IAM roles, KMS and CloudWatch Logs. Each policy is attached to that role
using `aws_iam_policy_attachment`.

Permissions use explicit actions, project-prefixed ARNs, project tags and service
conditions where configured. Some discovery and creation calls still use wildcard
resources. This is a scoped starting point, not a claim that least privilege is
fully enforced: IAM policy creation and attachment still need a boundary review
before shared-account or production use. See [SECURITY.md](SECURITY.md).

## Checks before a change is committed

```powershell
# A fresh data directory avoids any previously initialized S3 backend.
$env:TF_DATA_DIR = Join-Path (Get-Location).Path ".tools/terraform-validation"
terraform -chdir=infra/bootstrap fmt -check -recursive
terraform -chdir=infra/bootstrap init -backend=false -input=false -lockfile=readonly
terraform -chdir=infra/bootstrap validate

gitleaks dir . --config .gitleaks.toml --redact --no-banner
trivy config --tf-vars infra/bootstrap/terraform.tfvars.example --severity HIGH,CRITICAL --exit-code 1 infra
```

Terraform initialization and Trivy's policy updates need network access. These
checks do not need AWS credentials and do not run `plan`, `apply` or `destroy`.
CI also scans Git history for secrets. Remove `TF_DATA_DIR` from your shell
with `Remove-Item Env:TF_DATA_DIR` before returning to normal backend use. Install Gitleaks and Trivy from their
official releases and verify the published checksums before running them.

The workflow uses read-only GitHub permissions, pinned action commits, verified
scanner downloads and the committed Terraform provider lock file. AWS deployment
is a separate, manual step.

## Failure drills

The manifests in [manual-manifests/vllm](manual-manifests/vllm) were written by
hand, before moving to the vLLM production-stack Helm chart. The drills below
were run against them: a Deployment with 2 replicas, required pod anti-affinity
across nodes, and a PodDisruptionBudget.

[![Watch the failure drills](https://img.youtube.com/vi/Y_nYAxfHuXs/hqdefault.jpg)](https://youtu.be/Y_nYAxfHuXs)

| # | Drill | Result |
| - | ----- | ------ |
| 1 | Delete a pod | The replacement was running after 10s and ready after about 7 min. |
| 2 | Drain a node (blocked) | `minAvailable: 2` with 2 replicas allowed no evictions. |
| 3 | Drain a node (success) | With `minAvailable: 1` the pod was evicted. Its replacement stayed Pending, because the node was cordoned and anti-affinity ruled out the other one. |
| 4 | Uncordon the node | The Pending pod was scheduled and running within seconds. |

**Not tested yet:** live requests during a drain, and a sudden node failure.
