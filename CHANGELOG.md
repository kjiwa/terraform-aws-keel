# Changelog

## v0.15.0

### Changed

- modules/audit: the metric filters set no `default_value`, so each audit metric exists only in hours with a matching event. A custom metric bills only for hours in which it reports, and three always-zero metrics cost about 0.90 USD a month. The alarms read the metric through `FILL(m1, 0)`, which keeps their timing: ALARM for 5 minutes after an event, and again for an event after that. Upgrade: the filters and alarms update in place.

## v0.14.0

### Changed

- modules/vpc-origin-repoint: `schedule_expression` defaults to `rate(5 minutes)`, not `rate(1 minute)`. An idle run is 12 CloudTrail-recorded API calls, about 17,000 management events a day at one run a minute. Upgrade: whatever the instance-running run misses or defers (a missed event, an origin still deploying when its wait ran out, a secondary role that backed off, the sweep) now waits up to 5 minutes for the next run; set `schedule_expression` to keep the old cadence.

### Added

- modules/ami-updater: input `schedule_expression` (default `rate(1 day)`), the time of the updater's one run a day: `rate(1 day)` or `cron(<minute> <hour> * * ? *)`, in UTC.

## v0.13.0

### Added

- modules/ami-updater: a refresh it starts is recorded in the SSM parameter `/<name_prefix>/ami-updater/refresh-reason` as `{time, refresh_id, reason}`, written after `StartInstanceRefresh` returns and never on a dry run. The reason names the instance, its AMI, the AMI's age, the limit and the target. New output `refresh_reason_param` (`{ name, arn }`), and the result of a run gains `reason`. The Lambda role gains `ssm:PutParameter` on that parameter only.

## v0.12.0

### Changed

- modules/error-pages: the status link is a muted footer below the card, not a line inside it. With `suite`, `suite_css` must provide `.gate-footer`, so take a kit that has it.

## v0.11.0

### Changed

- **Breaking:** modules/error-pages: `suite` is `{ name, url }` and needs the new input `suite_css`, the suite kit stylesheet (first line `/* suite-kit 1 */`). The page inlines the kit and uses its bar, gate card and buttons; the bar holds the home link only. Remove `apps` from `suite` and drop `current_app`, which is gone along with the app switcher. Pages without `suite` are unchanged.

## v0.10.2

### Fixed

- modules/error-pages: "Try again" reloads the address that failed instead of going to `/`.

## v0.10.1

### Fixed

- modules/error-pages: in forced-colors mode the app switcher underlined every app, not only the current one.

## v0.10.0

### Changed

- **Breaking:** modules/error-pages: `theme_css` sets `--text` and `--on-accent`; rename `--fg` to `--text` and `--accent-fg` to `--on-accent`.
- modules/error-pages: the page is a gate card, 26rem wide, with a full-width "Try again" button and the status link as a text link. Its title is `<heading> - <suite name>`, or `<heading> - <title>` without a suite. `theme_css` can now override `--radius`, and `--font-display` sets the heading and wordmark font.

### Added

- modules/error-pages: optional `suite` (a navigation bar with a script-free app switcher), `current_app`, `icon_svg` (served at `/_errors/icon.svg`) and `fonts` (served from `/_errors/fonts/`).

## v0.9.1

### Changed

- modules/error-pages: the pages use `--font-body` from `theme_css` when it is set.

## v0.9.0

### Added

- modules/error-pages: private S3 bucket (SSE-S3, TLS-only) read by one CloudFront distribution through an origin access control, holding `_errors/502.html`, `503.html` and `504.html`. The pages have no script, follow the light or dark scheme, link to `/` and optionally to `status_url`, and take a `theme_css` that replaces the bundled tokens. Outputs `origin`, `path_pattern` and `custom_error_responses` (real status kept, 10 s error caching) plug into the distribution's origin, ordered behavior and `custom_error_response` blocks.

## v0.8.0

### Added

- modules/memory-floor: Lambda that moves an Auto Scaling group's memory floor (`MemoryMiB.Min` on every override of the mixed instances policy) when invoked with `{"floor": MIB}`, so an instance can request a resize without holding `UpdateAutoScalingGroup` and the launch permissions AWS requires with it. It rejects a floor that is not a power of two within `memory_mib`, and refuses a group whose overrides disagree.

## v0.7.0

### Added

- scripts/memory-fit-check.sh: read-only verdict (`up MIB`, `down MIB`, `at-max`, `stay`) on an instance's memory floor, from the app cgroup's `memory.current` and `oom_kill`, `/proc/pressure/memory` and swap in use. It keeps the last 3 samples and 30 daily maximums in a state directory, and any unreadable input prints `stay`. `down` needs a sample on every one of the last 14 days, and a change in RAM drops the history so each resize starts a fresh window.

## v0.6.1

### Added

- `vpc-origin-repoint` input `require_instance` (default true) decides whether a plan fails when the Auto Scaling group has no running instance. A deployment whose group is scaled to zero and woken in one apply sets it false. `active` now only enables or disables the two rules.

## v0.6.0

### Added

- modules/vpc-origin-repoint: one `aws_cloudfront_vpc_origin` and one SSM id parameter per role, and a Lambda that, on an instance-running event and on a schedule, repoints the distribution's origins at the Auto Scaling group's running instance (create the new VPC origin, move the distribution, wait for the deploy, delete the old one). `roles` names each origin and its port; exactly one is primary and always attempts, the others back off near the VPC origin quota and never block it. `name_suffix` and `ssm_suffix` per role let a consumer keep existing VPC origin and parameter names. `active = false` disables the rules and the running-instance requirement for a group scaled to zero.
- modules/vpc-origin-repoint: the Lambda keeps a runtime budget from the invocation context. It starts a repoint step, and the second pass for a pending mark, only when the step's worst case fits before the 900 s timeout, leaves skipped work for the next tick, never cuts a CloudFront update short, and releases its lock before the deadline.

## v0.5.0

### Breaking

- dns: the module no longer takes an `aws.us_east_1` provider alias; the DNSSEC key and alias set `region = "us-east-1"` themselves. Remove the `providers` block (or its alias line) from the module call. State written by AWS provider 6.x already records each resource's region, so the plan shows no change; a state last written by an older provider needs `terraform apply -refresh-only` first, as the provider's Enhanced Region Support guide says.
- dns: hosted zones carry `prevent_destroy`. Removing a domain from `domains` now fails the plan until the zone is removed from state deliberately.
- audit: `backup_account_id` defaults to `null` instead of `""`. Pass `null` or omit it.
- data-volume: `backup.account_id` defaults to `null` instead of `""`.
- data-volume: the two AWS Backup S3 policies attach to the backup role only when the new `s3_recovery_enabled` is true (default false). A consumer whose `extra_backup_resource_arns` names an S3 bucket sets it to true; an S3 ARN without the flag fails validation, at plan when the ARN is known and at apply otherwise. Without the flag the plan detaches the two policies.
- scripts/common.sh: `resolve_region` returns non-zero when the tfvars file is missing or unreadable instead of printing `us-east-1`. A readable file without `primary_region` still yields `us-east-1`.

### Added

- ami-updater: `log_group_retention_days` (default 30) sets the log group's retention, and `ssm_parameters` values must start with `/`.
- scripts/ci-modules.sh: runs `init`, `validate` and `test` for every module.
- CI: a trivy config scan, ruff with the complexity rules, and the one-language check.

### Changed

- ami-updater: the Lambda bounds every AWS call (connect 3 s, read 8 s, two attempts) and reads its metric namespace from `METRIC_NAMESPACE`, which the module sets. The archive provider constraint is a floor (`>= 2.4`).
- audit, state-bucket, data-volume, backup-vault-account: KMS key policies are built with `aws_iam_policy_document` and ARNs use the provider's partition. Rendered policies are unchanged in the `aws` partition.
- scripts/rightsize-check.sh: every `aws` call carries connect and read timeouts (3 s, 8 s). The temporary file honours `TMPDIR` and is removed on exit and on INT or TERM; it is still one file.
- scripts/docs.sh: the terraform-docs download has connect and total timeouts, and a failing checksum command is reported as such instead of as a checksum mismatch.
- data-volume, backup-vault-account: the multi-line `backup` and `vault_lock` variable descriptions are one line; their detail moved to the module READMEs.

### Fixed

- backup-vault-account: the `source_account_id` description no longer says the source account can read copies.
- Script tests no longer leak temporary directories on a signal and honour `TMPDIR`.

## v0.4.0

### Added

- modules/ami-updater: daily Lambda that, when the SSM AMI parameter of an architecture has been published for `min_age_hours` (default 24) and differs from the launch template's latest version, writes a new launch template version and points the Auto Scaling group at it (`UpdateAutoScalingGroup`), so the group keeps pinning numeric versions and a Terraform-triggered refresh still follows template changes. It starts an instance refresh with `refresh_preferences` only when a running instance's AMI is older than `ami_max_age_days` (default 14) and a newer AMI is targeted. It skips a run while a refresh is in progress or a named alarm is in ALARM, publishes `AmiAgeDays`, and alarms fire when a running AMI is 7 days past `ami_max_age_days` and when the function errors. `dry_run` logs without writing.

## v0.3.0

### Added

- scripts/rightsize-check.sh: read-only Spot scale-back decision for apps to vendor. `rightsize-check.sh REGION ASG_NAME MIN_UPTIME_HOURS` exits 0 to replace when the instance is Spot, past the uptime cooldown, and the cheapest eligible Spot pool in its AZ costs at most 75% of its own type and scores at least 5 on GetSpotPlacementScores; any other outcome, including an API failure, exits non-zero. Needs `ec2:GetSpotPlacementScores`, `ec2:DescribeSpotPriceHistory`, `ec2:GetInstanceTypesFromInstanceRequirements` and `autoscaling:DescribeAutoScalingGroups`.

## v0.2.1

### Fixed

- data-volume: `aws_kms_key.data`, `aws_kms_key.backup` and `aws_backup_vault.this` gain `prevent_destroy`. Leaving cross_account or disabling backups scheduled the volume's key for deletion while the volume still used it; the plan now errors instead.

## v0.2.0

### Added

- data-volume: encrypted EBS data volume with `prevent_destroy` and an AWS Backup plan (local, cross_region, cross_account, disabled). `vault_kms` selects `aws_managed` or `cmk` for the vaults; `extra_backup_resource_arns` adds resources such as an S3 bucket to the selection.
- backup-vault-account: `vault_reader_source_role_path` (default `/`) for a vault reader source role that has an IAM path.

### Fixed

- dns: `records` rejects NS and SOA records at a zone apex; Route 53 creates them with the zone.

### Changed

- backup-vault-account: the `source_account_id` description lists the key access the source account is granted.

## v0.1.2

### Fixed

- audit: the trail and log buckets gain an `expire-delete-markers` lifecycle rule. Expiring current versions leaves delete markers; once `noncurrent_version_expiration` removed the versions beneath them, the markers stayed forever.
- state-bucket: the `expire-noncurrent-versions` rule also removes expired delete markers, for the same reason.

### Added

- audit: `password_policy_enabled` (default `true`) opts out of managing the account password policy.

### Changed

- audit: `aws_iam_account_password_policy.strict` is now indexed. A `moved` block ships in the module; a consumer plan shows a state move only.

## v0.1.1

### Changed

- audit: the `iam-policy-change` metric filter now requires `eventSource = iam.amazonaws.com` and matches an explicit list of event names instead of `Put*Policy`-style wildcards. Existing consumers get a changed filter pattern on apply. The list adds `UpdateAssumeRolePolicy` and the permissions-boundary and policy-version events, and no longer matches unrelated events in other services.
- audit: the CloudTrail-to-CloudWatch Logs role trust is conditioned on `aws:SourceAccount` and `aws:SourceArn` (the trail).
- audit: the Access Analyzer notification no longer includes the `Actions` field; the array-valued `$.detail.action` path does not render in an input template.
- backup-vault-account: the restore role trust is conditioned on `aws:SourceAccount` (this account).
- state-bucket: resources are renamed from `tfstate_web` to `this`. `moved` blocks ship in the module; a consumer plan shows state moves only.

### Removed

- audit: the `moved` blocks that mapped `aws_kms_key.audit` and `aws_kms_alias.audit` to index `[0]`. v0.1.0 already uses the indexed addresses.

### Fixed

- scripts/hygiene.sh also rejects the names of consuming projects.
