# Bootstrap

One-time stack, run by hand from my laptop. It creates the role that everything
else runs as:

- the **cluster runner role** (`vllm-eks-serving-stack-cluster-runner`), one-hour
  max session
- **nine managed policies** for it (state, network, security groups, nodes, EKS,
  EKS roles, KMS, logs, ECR), each attached only to that role
- a GitHub **`vllm-eks-serving-stack-cluster` environment** in my repo that only runs on `main`,
  holding everything the CD workflow needs (see [What goes into GitHub](#what-goes-into-github))
- an **EKS admin user and role** (`vllm-eks-serving-stack-eks-cluster-admin`,
  `...-admin-role`) for human `kubectl` access, see
  [EKS admin access](#eks-admin-access)

Two things can assume the role:

- my IAM user (`bootstrap_runner`), as a backup way in if CI breaks
- GitHub Actions jobs that run in the `vllm-eks-serving-stack-cluster` environment, through OIDC, so no
  stored keys. Jobs on other branches or PRs get a different OIDC subject and
  can't match the trust policy. My repo uses GitHub's immutable subject format
  (`repo:<owner>@<owner id>/<repo>@<repo id>:environment:...`), so bootstrap
  looks the ids up through the GitHub provider

It doesn't create the state bucket, my IAM user, GitHub's OIDC provider, any
access keys, or any VPC/EKS resources (including the EKS access entry for the
admin role). Those either already exist or belong to the cluster stack.

This isn't a finished or production-tested setup. Read [SECURITY.md](../../SECURITY.md)
before applying it. The IAM escalation and KMS tagging risks listed there are
still open.

## What needs to exist first

- Terraform >= 1.10, < 2.0 (CI uses 1.17.1). 1.10 is the minimum because the
  backend uses S3 native lockfiles.
- AWS CLI v2 and Git Bash (the script is bash).
- An IAM user in the same account, logged in with `aws login`.
- An S3 bucket for state in eu-west-2. Its versioning, encryption, public
  access block and TLS-only policy are set up outside this stack. Nothing here
  checks them.
- GitHub's OIDC provider (`token.actions.githubusercontent.com`) already in the
  account. This stack only looks it up. It's shared with other projects, so
  destroying bootstrap leaves it alone.
- A GitHub token that can manage environments and variables on the repo. The
  script uses `GITHUB_TOKEN` if it's set, otherwise `gh auth token`. A
  fine-grained token limited to this repo, with **Administration** and
  **Variables** read/write, is safer than the full `gh` login token.
- Environments with branch rules need a public repo, or a paid GitHub plan for
  a private one. Check this before applying.

The AWS provider is pinned to 5.x (locked at 5.100.0). Moving to 6.x is its own
change. The GitHub provider is `integrations/github` 6.x (locked at 6.13.0).

## Setup

From `infra/bootstrap`:

```bash
cp terraform.tfvars.example terraform.tfvars
cp backend.hcl.example backend.hcl
```

Both copies are git-ignored. Fill in:

| Value | What it is |
| --- | --- |
| `account_id` | AWS account this may run in. The provider refuses any other account |
| `bucket_name` | state bucket the runner role gets access to |
| `bootstrap_runner` | my IAM user name, no ARN or path |
| `github_owner` | GitHub user/org that owns the repo |
| `github_repo` | repo name only, without the owner |
| `admin_cidr` | my public IP as /32, passed to the cluster stack through GitHub |

In `backend.hcl`, keep the bootstrap state key separate from the cluster's. Don't
put access keys in it.

## Running it

```bash
aws login --profile bootstrap-runner
./infra/bootstrap/bootstrap.sh plan
./infra/bootstrap/bootstrap.sh apply     # asks for "yes"
./infra/bootstrap/bootstrap.sh destroy   # asks for "yes"
```

Anything after the action goes straight to terraform, e.g.
`./infra/bootstrap/bootstrap.sh plan -target=aws_iam_role.cluster_runner`.

What the script does:

1. checks I'm logged in (`AWS_PROFILE`, default `bootstrap-runner`)
2. exports the login session as temporary keys. Provider 5.x can't read
   `aws login` sessions directly (see [TROUBLESHOOTING.md](../../TROUBLESHOOTING.md))
3. sets `GITHUB_TOKEN` for the GitHub provider, from the environment or `gh`
4. `terraform init` with `backend.hcl`
5. runs the action, never with `-auto-approve`

The exported keys are short-lived. If a long apply fails with an expired token,
log in again and rerun.

Look through the IAM changes in every plan before applying.

## Files

| File | What's in it |
| --- | --- |
| `bootstrap.sh` | local wrapper: login check, credentials, init, plan/apply/destroy |
| `terraform.tf` | Terraform/provider versions, S3 backend, region, allowed account |
| `locals.tf` | project name, region/account, runner role and EKS admin settings |
| `varriabes.tf` | inputs (filename typo kept from the original setup) |
| `iam-roles.tf` | GitHub OIDC provider lookup, the runner role, the EKS admin user and role |
| `iam-policy-document.tf` | trust policies and all the permission documents (runner, then EKS admin) |
| `iam-policies.tf` | managed policies and their attachments (runner: exclusive; EKS admin: per user/role) |
| `github.tf` | the GitHub environment, its `main`-only rule, its variables and secret, and the role ARN outputs |
| `.terraform.lock.hcl` | locked provider version and hashes |

`iam-policies.tf` uses `aws_iam_policy_attachment` on purpose for the runner's
policies. It's exclusive, so it owns the full list of who has each policy.
Don't attach these policies to anything else outside this file. The two EKS
admin policies use `aws_iam_user_policy_attachment` /
`aws_iam_role_policy_attachment`, which only manage their own pair.

## Using the role from a workflow

## What goes into GitHub

`github.tf` writes these into the `vllm-eks-serving-stack-cluster` environment, so CI never needs them
copied in by hand:

| Name | Kind | Value |
| --- | --- | --- |
| `AWS_ROLE_ARN` | variable | the cluster runner role |
| `TF_STATE_BUCKET` | variable | `bucket_name` |
| `TF_STATE_KEY` | variable | the cluster state path from `locals.tf` |
| `ADMIN_CIDR` | variable | `admin_cidr` |
| `EKS_ADMIN_ROLE_ARN` | variable | the EKS admin role, for the cluster stack's access entry |
| `AWS_REGION` | variable | `eu-west-2` |
| `AWS_ACCOUNT_ID` | secret | `account_id` |

`cd.yml` doesn't read `EKS_ADMIN_ROLE_ARN` or `AWS_REGION` yet. The cluster
stack needs a variable for the admin role ARN (e.g. `TF_VAR_eks_admin_role_arn`)
before the access entry can use it.

The secret is masked in GitHub logs, but Terraform still keeps its value in the
bootstrap state file. The state bucket has to stay private.

A job gets the role by running in the `vllm-eks-serving-stack-cluster` environment:

```yaml
permissions:
  contents: read
  id-token: write # lets the job ask GitHub for an OIDC token

jobs:
  plan:
    runs-on: ubuntu-latest
    environment: vllm-eks-serving-stack-cluster # required, or the trust policy rejects the token
    steps:
      - uses: aws-actions/configure-aws-credentials@<full commit SHA> # v4
        with:
          role-to-assume: ${{ vars.AWS_ROLE_ARN }}
          aws-region: eu-west-2
```

Because the environment only allows `main`, PRs can't use the role. To add an
approval before every run, add yourself as a required reviewer on the
environment in GitHub's settings.

## EKS admin access

How I get `kubectl` access to the cluster, separate from the CI runner:

```text
eks-cluster-admin user --(sts:AssumeRole + MFA)--> eks-cluster-admin-role
    --(EKS access entry, cluster stack)--> cluster-admin in Kubernetes
```

| Piece | Name | Can do |
| --- | --- | --- |
| user | `vllm-eks-serving-stack-eks-cluster-admin` | only `sts:AssumeRole` on the admin role (`...-eks-cluster-admin-assume` policy) |
| role | `vllm-eks-serving-stack-eks-cluster-admin-role` | only `eks:DescribeCluster` on `cluster/vllm-eks-serving-stack` (`...-admin-role-describe` policy), 1-hour sessions |
| trust | on the role | only that user, only when `aws:MultiFactorAuthPresent` is true |

What the role can do *inside* Kubernetes is decided by the EKS access entry
and access policy in the cluster stack (e.g. `AmazonEKSClusterAdminPolicy`),
not by IAM. Until that entry exists the role can describe the cluster but
`kubectl` gets `Unauthorized`.

Bootstrap does **not** make access keys or an MFA device, so neither ends up in
Terraform state. After apply, by hand:

1. assign a virtual MFA device to the user (console, or
   `aws iam create-virtual-mfa-device` + `enable-mfa-device`)
2. `aws iam create-access-key --user-name vllm-eks-serving-stack-eks-cluster-admin`,
   store it in a separate profile, never in the repo
3. add a profile that assumes the role with MFA:

   ```ini
   [profile eks-admin]
   source_profile = eks-admin-user
   role_arn       = <eks_cluster_admin_role_arn output>
   mfa_serial     = <the user's MFA device ARN>
   region         = eu-west-2
   ```

4. `aws eks update-kubeconfig --name vllm-eks-serving-stack --profile eks-admin`

Not verified yet: none of this has been applied or used against the cluster.

## What the cluster stack has to match

The permissions only work if the cluster stack:

- names the EKS cluster exactly `vllm-eks-serving-stack`
- tags everything `Project = "vllm-eks-serving-stack"`, easiest through
  `default_tags` in the provider
- names its IAM roles and policies with the `vllm-eks-serving-stack` prefix and
  no IAM path
- keeps its state at `projects/vllm-eks-serving-stack/terraform/state/main/terraform.tfstate` in the
  state bucket, since that's the only state path the runner can read and write

Tags only say which project a resource belongs to. They don't prove who created
it, and they aren't a permissions boundary.

## Checks without touching AWS

```bash
# separate data dir so this doesn't mess with the real S3 backend setup
export TF_DATA_DIR="$PWD/../../.tools/terraform-validation"
terraform fmt -check -recursive
terraform init -backend=false -input=false -lockfile=readonly
terraform validate
unset TF_DATA_DIR
```

Run from `infra/bootstrap`. Init may download the locked provider, but nothing
reads state or calls AWS. Passing validation only means the config is valid. It
doesn't mean AWS will allow every action in a real cluster apply or destroy.

The repo-wide Gitleaks and Trivy commands are in the [main README](../../README.md).
