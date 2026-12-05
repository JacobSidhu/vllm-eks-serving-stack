# Troubleshooting log

A record of problems I ran into while building this stack, what caused them,
and the changes I used to address them. Each entry includes a check so I can
confirm the fix instead of assuming it worked.

## Terraform version rejected during initialization

**Date:** 2026-11-19

**Status:** Version constraint updated; later commands moved past this error.

### What happened

I ran:

```powershell
terraform init --backend-config=backend.hcl
```

Terraform reported `Unsupported Terraform Core version`. My installed version
was 1.17.1, but `infra/bootstrap/terraform.tf` required `~> 1.5.0`.

### Why it happened

`~> 1.5.0` allows Terraform 1.5.x only. It does not allow every later 1.x release.

### What I changed

I changed the constraint in `infra/bootstrap/terraform.tf` to:

```hcl
required_version = ">= 1.5.0, < 2.0.0"
```

This removed the original 1.5.x-only restriction. During the security review,
the minimum was raised to 1.10.0 because the backend example uses S3 lockfiles.
The current requirement is `>= 1.10.0, < 2.0.0`.

### How to check

Run `terraform version`, then rerun the initialization command above. The Core
version error should be gone.

## Circular dependency when configuring the AWS provider

**Date:** 2026-11-19

**Status:** Provider region updated; the next plan reached credential loading.

### What happened

Terraform reported a cycle involving `local.aws`, `data.aws_region.current`,
`data.aws_caller_identity.current`, and the AWS provider.

### Why it happened

The provider used `local.aws.region`, which came from `data.aws_region.current`.
That data source needed the same provider to be configured first:

```text
AWS provider -> local.aws.region -> AWS region data source -> AWS provider
```

### What I changed

I set the provider's region directly in `infra/bootstrap/terraform.tf`:

```hcl
provider "aws" {
  region = "eu-west-2"
}
```

The provider no longer depends on those data sources. The current `locals.tf`
also sets its region to `eu-west-2` directly and keeps only the account lookup.

### How to check

Run `terraform plan` from `infra/bootstrap`. The dependency-cycle error should
be gone. A different error, such as missing credentials, is a separate issue.

## Terraform could not use credentials from aws login

**Date:** 2026-11-19

**Status:** Fixed in `infra/bootstrap/bootstrap.sh`; `plan` confirmed on 2026-11-30.

### What happened

`aws login --profile bootstrap-runner` succeeded. I selected that profile in
PowerShell and ran `terraform plan`, but Terraform reported:

```text
No valid credential sources found
failed to refresh cached credentials, no EC2 IMDS role found
```

The error also mentioned `169.254.169.254`, the EC2 instance metadata endpoint.

### Why it happened

The locked AWS provider version was 5.100.0. It could not directly use the
console login credentials created by `aws login`. After finding no usable
credentials, it tried EC2 instance metadata as a fallback.

The S3 backend did work with the same profile, because `terraform init` got past
the backend before `plan` failed. Terraform's built-in backend uses a newer AWS
SDK than provider 5.100.0.

### First workaround (replaced)

I first used a second profile, `bootstrap-terraform`, with a `credential_process`
that called `aws configure export-credentials --profile bootstrap-runner`.
I removed that profile so there's a single `bootstrap-runner` profile again.

### What I changed

`infra/bootstrap/bootstrap.sh` now does the export itself, after the login check:

```bash
creds="$(aws configure export-credentials --format env)"
eval "$creds"
unset AWS_PROFILE
```

This puts the session's temporary keys into the script's environment only.
Nothing is printed, and the keys are gone when the script exits. Terraform then
uses the keys rather than the profile.

The keys are short-lived. If a long `apply` fails with an expired token, run
`aws login --profile bootstrap-runner` again and rerun the script.

### How to check

In Git Bash, from the repo root:

```bash
aws login --profile bootstrap-runner
./infra/bootstrap/bootstrap.sh plan
```

On 2026-11-30 this got past credential loading and produced a plan for the
bootstrap stack.

Reference: [AWS CLI login and sharing credentials with older tools](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sign-in.html).

## Backend-free initialization still asked for AWS credentials

**Date:** 2026-11-19

**Status:** Encountered during local security validation; isolated validation used instead.

### What happened

`terraform init -backend=false -input=false -lockfile=readonly` encountered an
expired AWS login session in a checkout with previously initialized S3 backend
metadata. Backend-free checks should not need an authenticated AWS session.

### What I changed

I used a separate Terraform data directory for validation. From the repo root:

```powershell
$env:TF_DATA_DIR = Join-Path (Get-Location).Path ".tools/terraform-validation"
terraform -chdir=infra/bootstrap init -backend=false -input=false -lockfile=readonly
terraform -chdir=infra/bootstrap validate
```

This avoids reusing the checkout's existing backend metadata without deleting it.
Run `Remove-Item Env:TF_DATA_DIR` before returning to normal S3-backed operations.
This is a validation workaround, not a renewal of the expired AWS login session.

## Template for the next problem

Copy this section when something new comes up. Keep credentials and tokens out
of the log.

### Short description of the problem

**Date:** YYYY-MM-DD

**Status:** Investigating / Fix applied / Verified

**What I was trying to do:**

Describe the task and the directory where I ran the command.

**Command and error:**

```text
Paste the command and relevant error here, with sensitive values removed.
```

**Why it happened:**

Explain the cause. If it is still a guess, say what needs checking.

**What I changed:**

Record the file, setting, or command that addressed it.

**How I checked the fix:**

Record the verification command and what actually happened.

**What to remember next time:**

Add a short note or a link to the relevant documentation.

## Backend configuration changed after editing backend.hcl

**Date:** 2026-11-30

**Status:** Fixed with a one-time `-reconfigure`; later `init` runs succeeded.

### What happened

`./infra/bootstrap/bootstrap.sh plan` stopped at `terraform init` with:

```text
Error: Backend configuration changed
```

### Why it happened

I had changed the bucket and key in `infra/bootstrap/backend.hcl`. Terraform
saves the last backend settings in `.terraform/` and stops when they differ,
so it can ask whether to move existing state.

### What I changed

I checked the old location first. Its state had 0 resources and 0 outputs, so
there was nothing to move. Then, from `infra/bootstrap`:

```bash
terraform init -reconfigure -backend-config=backend.hcl -input=false
```

`-reconfigure` only rewrites the local `.terraform/` folder. If the old state
had held resources, `-migrate-state` would have been the right choice.

I didn't add `-reconfigure` to the script. Without it, `init` still warns me if
`backend.hcl` is ever pointed somewhere else by mistake.

### How to check

```bash
./infra/bootstrap/bootstrap.sh plan
```

`init` should finish with `Terraform has been successfully initialized!`.

## GitHub Actions could not assume the runner role

- **Date:** 2026-12-03
- **Stack:** `infra/bootstrap`, `.github/workflows/cd.yml`
- **Status:** fix written, **not verified yet**. Needs a bootstrap apply and a CD run.

### What happened

The CD workflow failed at "Assume the cluster runner role" after 12 retries:

```text
Could not assume role with OIDC: Not authorized to perform sts:AssumeRoleWithWebIdentity
```

The IAM console showed "Not configured" next to the GitHub identity provider.
That column is "Trusted identity propagation", an optional feature. It has
nothing to do with this error. The provider itself existed with audience
`sts.amazonaws.com`.

### Why it happened

The repo has GitHub's immutable OIDC subject turned on:

```bash
gh api repos/<owner>/<repo>/actions/oidc/customization/sub
# "use_immutable_subject": true
```

So the token's subject carries the owner and repo ids,
`repo:<owner>@<owner id>/<repo>@<repo id>:environment:<env>`. The trust policy
expected `repo:<owner>/<repo>:environment:<env>`. The condition is
`StringEquals`, so it never matched.

### What I changed

`github.tf` looks up the owner id (`data.github_user`) and repo id
(`data.github_repository`) and builds `local.github_oidc_subject` in the
immutable format. The trust policy uses that local. I kept the immutable
format instead of turning it off in GitHub, because a re-created repo or
account with the same name gets new ids and can't match.

### How to check

```bash
./infra/bootstrap/bootstrap.sh apply
```

The plan should show only the trust policy on the runner role changing. Then
run the Continuous Deployment workflow with `plan`. The "Assume the cluster
runner role" step should pass.

## Stale state lock after a failed apply

- **Date:** 2026-12-03
- **Stack:** `infra/bootstrap`
- **Status:** fix given, not confirmed in this log yet

### What happened

An apply failed with the credential error above (provider fell back to EC2
metadata). The next apply stopped with `Error acquiring the state lock` and
`PreconditionFailed` (HTTP 412) from S3.

### Why it happened

The failed run couldn't delete its `.tflock` file, so the lock stayed in S3.
The lock info named my own earlier run.

### What I changed

After checking no other Terraform run was using the bootstrap state, I exported
the session keys the same way `bootstrap.sh` does and removed the lock:

```bash
terraform force-unlock <lock id from the error>
```

I didn't use `-lock=false`.

### How to check

`./infra/bootstrap/bootstrap.sh plan` gets past `Acquiring state lock`.

## CD init failed with 403 on the cluster state file

- **Date:** 2026-12-03
- **Stack:** `infra/bootstrap`, `.github/workflows/cd.yml`
- **Status:** fix written, **not verified yet**. Needs a bootstrap apply and a CD run.

### What happened

After the OIDC fix, CD assumed the role but `terraform init` failed:

```text
Error refreshing state: Unable to access object ".../state/main/terraform.tfstate"
operation error S3: HeadObject, https response error StatusCode: 403 ... Forbidden
```

### Why it happened

The cluster state file didn't exist yet (first run). AWS's HeadObject docs say
that for a missing object S3 returns 404 if the caller has `s3:ListBucket`, and
403 if not. The role's `s3:ListBucket` had an `s3:prefix` condition, and a HEAD
request carries no prefix, so the condition didn't match and S3 answered 403.
Terraform treats 404 as "no state yet" but stops on 403.

### What I changed

Removed the prefix condition from `StateBucketList` in
`iam-policy-document.tf`, as Terraform's S3 backend docs list `s3:ListBucket`
on the bucket. Get/Put stay limited to the state and lock files. The role can
now see object names across the shared bucket; that's recorded in SECURITY.md.

### How to check

```bash
./infra/bootstrap/bootstrap.sh apply
```

Then run the CD workflow with `plan`. `terraform init` should finish and the
plan should run.

## CD apply failed with 403 on ec2:CreateSubnet

- **Date:** 2026-12-03
- **Stack:** `infra/bootstrap`, `infra/cluster`
- **Status:** **verified** 2026-12-03: after a bootstrap apply, the CD run at
  17:48 UTC created both public and both private subnets and the public route
  table. `CreateNatGateway` was not exercised in that run.

### What happened

The VPC was created, then the subnets failed:

```text
Error: creating EC2 Subnet: ... StatusCode: 403 ... UnauthorizedOperation:
... assumed-role/vllm-eks-serving-stack-cluster-runner/GitHubActions is not
authorized to perform: ec2:CreateSubnet on resource:
arn:aws:ec2:eu-west-2:<account>:vpc/vpc-... because no identity-based policy
allows the ec2:CreateSubnet action.
```

The denied resource is the **VPC**, not the new subnet.

### Why it happened

`CreateSubnet` is authorized against two resources: the new `subnet` and the
existing `vpc` (both required). In AWS's service authorization reference,
`aws:RequestTag/${TagKey}` is only listed on the subnet row; the vpc row only
supports `aws:ResourceTag/${TagKey}`. The only statement allowing
`CreateSubnet` was `NetworkCreateTagged`, which requires
`aws:RequestTag/Project`. That key is absent when the VPC is evaluated, so
`StringEquals` fails and nothing allows the VPC side. `CreateRouteTable` (vpc)
and `CreateNatGateway` (subnet, vpc, elastic-ip) have the same shape and would
have failed next.

### What I changed

Added `NetworkCreateInTaggedParent` to the `network` policy document in
`iam-policy-document.tf`: `CreateSubnet`, `CreateRouteTable` and
`CreateNatGateway` on `vpc/*`, `subnet/*` and `elastic-ip/*` in this
account/region, only when the parent already has `Project =
vllm-eks-serving-stack`. The new resource is still covered by the request-tag
statement. The VPC gets its Project tag from the cluster stack's
`default_tags`. SECURITY.md records the scope.

### How to check

```bash
./infra/bootstrap/bootstrap.sh apply
```

Then re-run the CD workflow. The subnets should be created. If a later 403
names a different parent resource, check that action's rows in the
authorization reference before widening anything.

## CD destroy failed with 403 on ec2:DisassociateAddress

- **Date:** 2026-12-05
- **Stack:** `infra/bootstrap`, `infra/cluster`
- **Status:** **untested workaround.** Not verified until a bootstrap apply
  followed by a successful CD destroy.

### What happened

CD `destroy` removed everything down to the VPC, then failed on the NAT
gateway's Elastic IP:

```text
Error: disassociating EC2 EIP (eipassoc-...): operation error EC2:
DisassociateAddress, https response error StatusCode: 403 ...
UnauthorizedOperation: ... assumed-role/vllm-eks-serving-stack-cluster-runner/
GitHubActions is not authorized to perform: ec2:DisassociateAddress on
resource: arn:aws:ec2:eu-west-2:<account>:*/* because no identity-based policy
allows the ec2:DisassociateAddress action.
```

The Elastic IP is left in AWS and in state; an unattached EIP is billed
until it is released.

### Why it happened (most likely)

`DisassociateAddress` is authorized against the `elastic-ip` and the
`network-interface` it is attached to (AWS service reference `ec2.json`,
checked 2026-12-05). The only statement allowing it was `NetworkChangeOwned`,
which requires `aws:ResourceTag/Project`. The EIP carries that tag, but a NAT
gateway's network interface is created and managed by AWS without our tags, so
the network-interface side had no matching allow. The `*/*` in the message does
not name which side failed, so this is inferred from the policy, not shown by
AWS.

### What I changed

Added `NetworkDisassociateEipFromEni` to the `network` policy document:
`ec2:DisassociateAddress` on `network-interface/*` in this account and region.
The EIP side still requires the Project tag, so only Project-tagged EIPs can be
detached. SECURITY.md records the wider network-interface scope.

### How to check

```bash
./infra/bootstrap/bootstrap.sh apply
```

Then re-run CD with `destroy`. The EIP should be disassociated and released.
If it still fails, decode the authorization message (with credentials allowed
to call `sts:DecodeAuthorizationMessage`, outside CI) to see which resource was
denied before widening anything else.
