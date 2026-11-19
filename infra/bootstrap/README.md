# Bootstrap IAM

This directory creates the cluster runner role and nine managed policies. It
does not create the state bucket, the bootstrap IAM user, a VPC or an EKS cluster.
Use an existing bootstrap identity with enough permission to create this IAM
configuration. The runner role is intended for later cluster work.

## Prerequisites

- Terraform 1.10 or newer, below 2.0. CI currently uses 1.17.1.
- AWS CLI v2, an existing same-account IAM user and an authenticated AWS profile.
- An existing S3 state bucket in eu-west-2. Configure private access, versioning,
  encryption and a transport-security policy on that bucket separately; this
  module does not enforce its settings.

The AWS provider remains on major version 5, locked to 5.100.0. Upgrading it is
a separate change requiring review. The Terraform minimum is 1.10 because the
backend example uses native S3 lockfiles.

## Local setup

From this directory:

```powershell
Copy-Item terraform.tfvars.example terraform.tfvars
Copy-Item backend.hcl.example backend.hcl
```

Edit both local files. `bucket_name` is the state bucket the future runner may
access. `bootstrap_runner` is the existing IAM user's name without a path or ARN.
The example backend key stores bootstrap state separately from the cluster state
key allowed by the runner policy.

Authenticate using your existing profile. If using `aws login` with provider 5,
follow the credential-process workaround in [the troubleshooting log](../../TROUBLESHOOTING.md).
Then initialize and inspect the plan:

```powershell
$env:AWS_PROFILE = "bootstrap-terraform"
terraform init --backend-config=backend.hcl
terraform plan
```

Review IAM additions and removals before running `terraform apply` yourself.
Initialization can access the configured state backend. The backend file contains
settings only; put no access keys in it.

## File map

| File | Purpose |
| --- | --- |
| terraform.tf | Terraform/provider requirements and AWS region |
| locals.tf | Project naming, account lookup and role settings |
| varriabes.tf | Input declarations; filename spelling retained from the original setup |
| iam-policy-document.tf | Trust policy and service permission documents |
| iam-policies.tf | Managed policies and their exclusive attachments |
| iam-roles.tf | One runner role with a one-hour maximum session |
| .terraform.lock.hcl | Provider selection and verified package hashes |

The cluster stack must use the same project name and supply `Project` tags to
match these permissions. In its provider, configure `default_tags` with
`Project = "vllm-eks-serving-stack"`. That cluster configuration is not present
in this repository yet.

Read [SECURITY.md](../../SECURITY.md) before deployment. In particular, creating
custom IAM policies and attaching them to project roles is not a fully enforced
least-privilege boundary, and runner policies must not be shared casually with
other identities.

## Offline AWS checks

```powershell
# Use a separate data directory if this checkout already has a configured backend.
$env:TF_DATA_DIR = Join-Path (Resolve-Path ../..).Path ".tools/terraform-validation"
terraform fmt -check -recursive
terraform init -backend=false -input=false -lockfile=readonly
terraform validate
```

These avoid AWS state and API access, although initialization may download the
locked provider. Successful validation checks Terraform configuration; it does
not prove AWS will authorize every action during a cluster apply or destroy.

After these checks, run `Remove-Item Env:TF_DATA_DIR` before using the normal
S3-backed workflow again. This keeps validation data separate from backend metadata.
