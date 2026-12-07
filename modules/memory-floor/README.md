# memory-floor

Moves an Auto Scaling group's memory floor on demand, for a caller that must not hold the permissions to do it.

The floor is the `MemoryMiB.Min` on every override of the group's mixed instances policy. AWS refuses `UpdateAutoScalingGroup` unless the caller can also launch from the group's templates and pass their instance role, which on an instance would be a privilege escalation. This function holds those permissions; the instance may only invoke it.

Invoke it with `{"floor": MIB}`. It rejects, with a function error, a floor that is not an integer, not a power of two, or outside `memory_mib`. It reads the group, requires every override to agree on the current floor, and returns `{"previous", "floor", "changed"}`. An equal floor changes nothing. Otherwise it writes the policy back with the new floor on every override and everything else kept; the template's name is dropped where describe returns it beside the id, since update accepts only one.

The new floor applies to the next launch only: the function starts no refresh, so the caller replaces the running instance itself. It reads and writes the whole policy without a lock, as ami-updater's daily run does; the window between its describe and its update is milliseconds, and reserved concurrency is not used because an account at the default limit of ten cannot reserve any.

The group must use a mixed instances policy with attribute-based overrides (`InstanceRequirements`). Terraform that manages the policy should ignore changes to the floor, or it will move the floor back on the next apply.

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
| [aws_cloudwatch_log_group.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/cloudwatch_log_group) | resource |
| [aws_iam_role.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role) | resource |
| [aws_iam_role_policy.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/iam_role_policy) | resource |
| [aws_lambda_function.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lambda_function) | resource |
| [archive_file.this](https://registry.terraform.io/providers/hashicorp/archive/latest/docs/data-sources/file) | data source |
| [aws_caller_identity.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/caller_identity) | data source |
| [aws_iam_policy_document.assume_role](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_iam_policy_document.this](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/iam_policy_document) | data source |
| [aws_partition.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/partition) | data source |
| [aws_region.current](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/region) | data source |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| asg\_name | Name of the Auto Scaling group whose memory floor the function moves (string). | `string` | n/a | yes |
| function\_name | Name of the Lambda function (string); the caller chooses it so its own IAM policy can reference the function's ARN without a dependency cycle. | `string` | n/a | yes |
| launch\_template\_ids | Launch template ID per architecture the group uses (map of string); scopes the RunInstances and CreateTags that UpdateAutoScalingGroup requires of its caller. | `map(string)` | n/a | yes |
| memory\_mib | Bounds in MiB the function accepts for the floor (object): min and max, each a power of two from 512 to 1048576, min no greater than max. | ```object({ min = number max = number })``` | n/a | yes |
| instance\_role\_arns | ARNs of the IAM roles behind the launch templates' instance profiles (list of string). UpdateAutoScalingGroup needs the caller to be able to pass them; leave empty for templates without an instance profile. | `list(string)` | `[]` | no |
| log\_group\_retention\_days | Days to retain the function's CloudWatch log group (number). Must be a retention value CloudWatch Logs accepts. | `number` | `30` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| function\_arn | Function ARN, for an invoke permission on the caller's role. |
| function\_name | Function name; invoke it with {"floor": MIB} to move the group's memory floor. |
<!-- END_TF_DOCS -->
