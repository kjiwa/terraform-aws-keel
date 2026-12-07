# terraform-aws-keel

Shared Terraform modules and scripts for single-instance AWS apps: audit, finops, DNS, state, and backup governance, plus the encrypted data volume with its AWS Backup plan, an AMI updater and a memory-floor function for Auto Scaling groups, the CloudFront VPC-origin repoint for a replaced instance, CloudFront error pages, and read-only Spot rightsize and memory-fit checks that apps vendor onto their instances. Each app keeps its own compute, edge and delivery: what serves the origin and how releases reach the instance differ between apps and are not shared.

## Modules

| Module | Purpose |
| --- | --- |
| [`modules/audit`](modules/audit) | CloudTrail in an Object-Locked bucket, optional KMS, Access Analyzer, S3 access logging, tamper alarms, password policy. |
| [`modules/finops`](modules/finops) | Monthly cost budget with alerts and a cost anomaly monitor. |
| [`modules/dns`](modules/dns) | Route 53 hosted zones, optional DNSSEC per domain, extra records. |
| [`modules/state-bucket`](modules/state-bucket) | S3 bucket for Terraform state: versioned, TLS-only, optional KMS. |
| [`modules/backup-vault-account`](modules/backup-vault-account) | Backup-account side of cross-account AWS Backup: KMS key, copy-in vault, optional Vault Lock, restore role. |
| [`modules/ami-updater`](modules/ami-updater) | Daily Lambda that writes launch template versions for the newest AL2023 AMI, points the Auto Scaling group at them, and starts an instance refresh only when a running AMI is too old. |
| [`modules/memory-floor`](modules/memory-floor) | Lambda an instance invokes to move an Auto Scaling group's memory floor, so the instance never holds the permissions that `UpdateAutoScalingGroup` requires. |
| [`modules/vpc-origin-repoint`](modules/vpc-origin-repoint) | CloudFront VPC origins that follow an Auto Scaling group's instance: a Lambda repoints them on every replacement, within its own runtime budget. |
| [`modules/error-pages`](modules/error-pages) | Static 502, 503 and 504 pages for a CloudFront distribution: private S3 bucket with OAC, script-free light and dark HTML with a retry link, optional suite bar, theme, icon, fonts and status link. |
| [`modules/data-volume`](modules/data-volume) | Encrypted EBS data volume with an AWS Backup plan: local, cross-region or cross-account copies, AWS-managed or customer-managed vault keys. |

## Scripts

| Script | Purpose |
| --- | --- |
| [`scripts/rightsize-check.sh`](scripts/rightsize-check.sh) | Exit 0 when a cheaper Spot pool than the running type has capacity, so the caller replaces the instance. |
| [`scripts/memory-fit-check.sh`](scripts/memory-fit-check.sh) | Prints `up MIB`, `down MIB`, `at-max` or `stay` for an instance's memory floor, from the app's cgroup, memory pressure and swap. |

`memory-fit-check.sh STATE_DIR CGROUP RAM_MIB FLOOR_MIB MIN_MIB MAX_MIB` appends one sample to `STATE_DIR` per run: the last 3 samples and a daily maximum for 30 days. It prints `up` with the next power of two above the floor (capped at the maximum) when `oom_kill` grew, memory pressure (`some avg300`) was at least 10 on 3 consecutive samples, or use was over 85% of RAM on 3; `at-max` when `up` is due at the maximum; `down` with half the floor (floored at the minimum) after a sample on each of the last 14 days (and today), every daily maximum under 25% of RAM and no pressure or swap; otherwise `stay`. An unreadable input prints `stay` with the reason on stderr, and an unparseable history file is dropped. A change in `RAM_MIB` drops the history, so a resize starts a fresh window. The caller owns the resize. `PSI_FILE` and `SWAP_FILE` override `/proc/pressure/memory` and `/proc/meminfo`.

## Usage

Pin every module to a release: the tag's commit SHA in `ref`, with the tag in a trailing comment.

```hcl
module "dns" {
  source = "git::https://github.com/kjiwa/terraform-aws-keel.git//modules/dns?ref=<release commit SHA>" # vX.Y.Z

  name_prefix = "example"
  domains     = { "example.com" = { dnssec = true } }
}
```

Each module README lists its inputs, outputs, and version requirements.

## Versioning

Releases follow semantic versioning. Before 1.0, a minor release may change inputs or resource addresses; the release notes list the `moved` blocks a consumer needs.

## Testing

```sh
sh scripts/ci-modules.sh
sh scripts/tests/run.sh
pip install -r requirements-dev.txt && pytest
pre-commit run --all-files
```

`scripts/tf.sh` runs Terraform for one root and one config directory (see its header), `scripts/ci-modules.sh` runs init, validate and test for every module, and `scripts/common.sh` holds the shared shell helpers they source.

The module tests use mocked providers and need no AWS credentials. `scripts/docs.sh` regenerates the module READMEs between their terraform-docs markers.
