# vpc-origin-repoint

Keeps a CloudFront distribution's VPC origins pointed at an Auto Scaling group's running instance.

A VPC origin targets one instance ARN, and CloudFront refuses to change that ARN while a distribution references the origin, so a replacement instance leaves the distribution on a dead origin. A Lambda, run when an instance enters `running` and on a schedule, creates a new VPC origin for the running instance, moves the distribution's origin to it, waits for the deploy, deletes the old one, and publishes the live id to an SSM parameter. The distribution reads that parameter, so Terraform never reverts a repoint. The VPC origins this module creates only seed the parameters.

## Roles

`roles` maps a role to one origin of the distribution, matched by `origin_id`. One role is `primary`: it always attempts a repoint. The others back off while the account holds 20 or more VPC origins (the quota is 25) and never block the primary; a failed secondary stays on its old origin until the next tick.

## Names

Every name derives from `name` and the role's two optional suffixes:

| Resource | Name |
| --- | --- |
| VPC origin | `<name><name_suffix>-<vpc_origin_generation>` (tag `Name`: `<name><name_suffix>-vpc-origin`) |
| Id parameter | `/<name>/edge/vpc-origin<ssm_suffix>` |
| Lambda, role, policy, schedule rule | `<name>-repoint` |
| Instance-running rule | `<name>-repoint-instance-running` |
| Lock and pending parameters | `/<name>/edge/repoint-lock`, `/<name>/edge/repoint-pending` |
| VPC origins the Lambda creates | `<name>-<instance id><name_suffix>` |

One role with no suffixes gives `<name>-1` and `/<name>/edge/vpc-origin`. Roles `web` (`ssm_suffix = "/web"`) and `api` (`name_suffix = "-api"`, `ssm_suffix = "/api"`) under `name = "app"` give VPC origins `app-1` and `app-api-1` and parameters `/app/edge/vpc-origin/web` and `/app/edge/vpc-origin/api`.

## Instance and ordering

The instance is found by the `aws:autoscaling:groupName` tag. Pass the group's `id` as `asg_name` so a first apply waits for the group to launch an instance. CloudFront rejects a VPC origin without a real target, so with the default `require_instance = true` the plan fails when the group has none. A deployment whose group is scaled to zero and woken in one apply sets `require_instance = false`: its VPC origins already exist, so the placeholder target is ignored by the lifecycle (an origin first created that way is rejected by CloudFront). `active = false` disables both rules.

The distribution's origins take their `vpc_origin_id` from `vpc_origin_ids`, and their `domain_name` is written by the Lambda from the instance's private DNS name, so the distribution should ignore changes to both.

## Runtime budget

The Lambda's timeout is 900 s. It reads its own deadline from the invocation context and starts a step only when the step's worst case fits: a role's repoint needs a VPC origin wait, the distribution wait and a release margin; the second pass for a pending mark needs a whole pass. A skipped step waits for the next tick, a CloudFront update is never cut short, and the lock is released before the deadline on every exit path. The constants and their arithmetic are in `lambda/repoint.py`.

## Testing

`pytest modules/vpc-origin-repoint` runs the Lambda tests; `terraform test` runs the module tests.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| terraform | >= 1.15 |
| archive | >= 2.4 |
| aws | >= 6.45 |

## Resources

| Name | Type |
| ---- | ---- |
| [aws_cloudfront_vpc_origin.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudfront_vpc_origin) | resource |
| [aws_cloudwatch_event_rule.instance_running](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_rule) | resource |
| [aws_cloudwatch_event_rule.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_rule) | resource |
| [aws_cloudwatch_event_target.instance_running](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_target) | resource |
| [aws_cloudwatch_event_target.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_event_target) | resource |
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_iam_role.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_lambda_function.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_function) | resource |
| [aws_lambda_permission.instance_running](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_permission) | resource |
| [aws_lambda_permission.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_permission) | resource |
| [aws_ssm_parameter.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ssm_parameter) | resource |
| [archive_file.this](https://registry.terraform.io/providers/hashicorp/archive/latest/docs/data-sources/file) | data source |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.assume_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_instances.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/instances) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| asg\_name | Auto Scaling group whose running instance the VPC origins target (string). Pass the group's id, not a literal, so a first apply waits for the group to launch an instance. | `string` | n/a | yes |
| distribution\_arn | ARN of that distribution (string); the Lambda's CloudFront write access is scoped to it. | `string` | n/a | yes |
| distribution\_id | ID of the CloudFront distribution whose origins the Lambda repoints (string). | `string` | n/a | yes |
| name | Prefix of every resource name and SSM parameter path this module creates (string, lowercase letters, digits and hyphens). | `string` | n/a | yes |
| region | Region of the instance, the SSM parameters and the Lambda (string). | `string` | n/a | yes |
| roles | Origins of the distribution that follow the instance, keyed by role (map of object): the distribution's origin id, the instance port, exactly one primary, name\_suffix appended to the VPC origin name, and ssm\_suffix appended to the id parameter's path. The primary always repoints; the others back off when the account nears the VPC origin quota. | ```map(object({ origin_id = string http_port = number primary = optional(bool, false) name_suffix = optional(string, "") ssm_suffix = optional(string, "") }))``` | n/a | yes |
| active | Whether the schedule and the instance-running rule are enabled (bool). When false the rules are disabled, for a group scaled to zero. | `bool` | `true` | no |
| log\_group\_retention\_days | Days to retain the Lambda's CloudWatch log group (number). Must be a retention value CloudWatch Logs accepts. | `number` | `30` | no |
| require\_instance | Whether the plan fails when the Auto Scaling group has no running instance (bool). CloudFront rejects a VPC origin created without a real target, so leave it true for a new deployment. Set it false for one whose group may be scaled to zero and woken in a single apply: its VPC origins already exist, and a placeholder target is ignored by their lifecycle. | `bool` | `true` | no |
| schedule\_expression | EventBridge schedule of the reconcile that picks up whatever the instance-running run missed or deferred (string): a missed event, an origin still deploying when its wait ran out, a secondary role that backed off, the sweep of replaced origins. | `string` | `"rate(5 minutes)"` | no |
| vpc\_origin\_generation | Suffix of each VPC origin's name, which CloudFront requires to be unique per account (number). Bump it to force a clean replacement. | `number` | `1` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| function\_arn | Repoint Lambda function ARN. |
| function\_name | Repoint Lambda function name; invoke it to reconcile outside its triggers. |
| vpc\_origin\_ids | Live VPC origin id per role, read from SSM so a repoint is not reverted; the distribution's origins take their vpc\_origin\_id from it. |
<!-- END_TF_DOCS -->
