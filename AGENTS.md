# Working in this repository

Read README.md, SECURITY.md and infra/bootstrap/README.md before changing IAM.
They distinguish the controls implemented in code from the gaps still being
worked through. Do not describe this as a complete or production-tested EKS stack.

## Permission changes

- Keep the bootstrap identity separate from the cluster runner role. Trust belongs
  in the assume-role policy; service permissions belong in the managed policies.
- Preserve the user's choice of `aws_iam_policy_attachment`. Its exclusive
  attachment behavior is intentional for these dedicated policies.
- Start with the smallest action and resource scope supported by AWS. Explain
  wildcard resources, tag conditions and service delegation in SECURITY.md.
- Tags identify a project, not who created a resource. Do not call a name prefix
  or a tag an enforced permissions boundary.
- Keep the IAM escalation and KMS tagging risks visible until they are resolved.
  A passing scanner is not evidence that those risks have disappeared.
- Verify action/resource/condition support against AWS's authorization reference
  before expanding access to fix an AccessDenied error.

## Verification

Run Terraform formatting, backend-free initialization and validation, then
Gitleaks and Trivy using the commands in README.md. Do not silently suppress a
finding to make CI green. Record tool versions and explain accepted findings.
No local or CI scan authorizes an AWS apply, destroy, or credential change.

## Files and commits

Keep real tfvars, backend.hcl, state, saved plans, credentials and generated scan
reports out of Git. Keep sanitized examples and .terraform.lock.hcl in Git.
Never print credentials while diagnosing authentication. If a credential is
exposed, revoke it before treating removal from the repository as sufficient.

Write comments that explain a decision, its assumptions and its limits. Record
new setup problems and verified fixes in TROUBLESHOOTING.md. Update documentation
when behavior changes; do not label an untested workaround as a verified fix.
