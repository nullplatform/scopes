output "permissions_role_arn" {
  description = "ARN of the permissions role assumed by the nullplatform agent role"
  value       = local.iam_create ? aws_iam_role.nullplatform_agent_permissions[0].arn : ""
}

output "permissions_role_name" {
  description = "Name of the permissions role"
  value       = local.iam_create ? aws_iam_role.nullplatform_agent_permissions[0].name : ""
}

output "permissions_role_id" {
  description = "ID of the permissions role"
  value       = local.iam_create ? aws_iam_role.nullplatform_agent_permissions[0].id : ""
}

output "scope_roles_template_url" {
  description = "URL of the scope role template: IAM.STACK.TEMPLATE_URL of the scope configuration"
  value       = local.scope_roles_create ? local.scope_roles_template_url : ""
}

output "scope_roles_stack_role_arn" {
  description = "ARN of the service role CloudFormation uses for the scope role stacks: IAM.STACK.ROLE_ARN of the scope configuration"
  value       = local.scope_roles_create ? aws_iam_role.scope_roles_stack[0].arn : ""
}
