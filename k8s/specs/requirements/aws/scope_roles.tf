################################################################################
# Scope roles (optional)
#
# The IAM role of each scope is created by CloudFormation from one fixed
# template, with a service role of its own. The role is created with no
# permissions, under scope_roles_path, with the permissions boundary, and
# trusted only by the scope's service account in this cluster.
#
# The permissions role can only ask for that stack, read the scope roles and
# remove what is attached to them when a scope is deleted. Policies are attached
# to a scope role by the services linked to the scope.
################################################################################

locals {
  scope_roles_create = local.iam_create && var.scope_roles_enabled

  scope_roles_account_id = data.aws_caller_identity.current.account_id
  scope_roles_region     = data.aws_region.current.region
  scope_roles_arn        = "arn:aws:iam::${local.scope_roles_account_id}:role${var.scope_roles_path}*"
  scope_roles_managed_by = "nullplatform-scope-roles"

  # IAM checks a role that does not exist by its name alone, without the path:
  # lookups must be allowed on both forms to get "not found" instead of a denial.
  scope_roles_lookup_arns = [
    local.scope_roles_arn,
    "arn:aws:iam::${local.scope_roles_account_id}:role/${var.scope_roles_name_prefix}-*",
  ]

  scope_roles_stack_prefix = "np-scope-role"
  scope_roles_stacks_arn   = "arn:aws:cloudformation:${local.scope_roles_region}:${local.scope_roles_account_id}:stack/${local.scope_roles_stack_prefix}-*/*"

  scope_roles_template_key = "nullplatform/scope-roles/${var.cluster_name}/scope-role.yaml"
  scope_roles_template_url = "https://${var.scope_roles_template_bucket}.s3.${local.scope_roles_region}.amazonaws.com/${local.scope_roles_template_key}"

  scope_roles_stack_role_name = "${local.policies_name_prefix}_scope_roles_cfn_role"
}

resource "aws_s3_object" "scope_role_template" {
  count = local.scope_roles_create ? 1 : 0

  bucket       = var.scope_roles_template_bucket
  key          = local.scope_roles_template_key
  content_type = "application/x-yaml"

  content = templatefile("${path.module}/templates/scope-role.yaml.tftpl", {
    name_prefix       = var.scope_roles_name_prefix
    path              = var.scope_roles_path
    boundary_arn      = var.scope_roles_boundary_arn
    managed_by        = local.scope_roles_managed_by
    oidc_provider_arn = var.scope_roles_oidc_provider_arn
    oidc_issuer       = try(split(":oidc-provider/", var.scope_roles_oidc_provider_arn)[1], "")
  })

  lifecycle {
    precondition {
      condition     = var.scope_roles_boundary_arn != "" && var.scope_roles_oidc_provider_arn != "" && var.scope_roles_template_bucket != ""
      error_message = "scope_roles_boundary_arn, scope_roles_oidc_provider_arn and scope_roles_template_bucket are required when scope_roles_enabled is true"
    }
  }
}

# Service role CloudFormation uses to create and delete the scope roles.
resource "aws_iam_role" "scope_roles_stack" {
  count = local.scope_roles_create ? 1 : 0

  name        = local.scope_roles_stack_role_name
  description = "Used by CloudFormation to create the IAM role of each scope"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "cloudformation.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.scope_roles_account_id }
        ArnLike      = { "aws:SourceArn" = local.scope_roles_stacks_arn }
      }
    }]
  })

  tags = local.iam_default_tags
}

resource "aws_iam_role_policy" "scope_roles_stack" {
  count = local.scope_roles_create ? 1 : 0

  name = "scope-roles"
  role = aws_iam_role.scope_roles_stack[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "CreateScopeRolesWithBoundary"
        Effect   = "Allow"
        Action   = ["iam:CreateRole"]
        Resource = local.scope_roles_arn
        Condition = {
          StringEquals                = { "iam:PermissionsBoundary" = var.scope_roles_boundary_arn }
          "ForAllValues:StringEquals" = { "aws:TagKeys" = ["scope_id", "managed-by"] }
        }
      },
      {
        Sid      = "TagScopeRolesOnCreation"
        Effect   = "Allow"
        Action   = ["iam:TagRole"]
        Resource = local.scope_roles_arn
        Condition = {
          "ForAllValues:StringEquals" = { "aws:TagKeys" = ["scope_id", "managed-by"] }
        }
      },
      {
        Sid      = "ReadAndDeleteScopeRoles"
        Effect   = "Allow"
        Action   = ["iam:GetRole", "iam:DeleteRole", "iam:ListRoleTags"]
        Resource = local.scope_roles_lookup_arns
      },
    ]
  })
}

resource "aws_iam_policy" "nullplatform_scope_roles_policy" {
  count = local.scope_roles_create ? 1 : 0

  name        = "${local.policies_name_prefix}_scope_roles_policy"
  description = "Ask CloudFormation for the IAM role of each scope, from one fixed template"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ScopeRoleStacks"
        Effect   = "Allow"
        Action   = ["cloudformation:CreateStack", "cloudformation:DeleteStack", "cloudformation:DescribeStacks", "cloudformation:DescribeStackEvents"]
        Resource = local.scope_roles_stacks_arn
      },
      {
        Sid      = "ReadScopeRoleTemplate"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "arn:aws:s3:::${var.scope_roles_template_bucket}/${local.scope_roles_template_key}"
      },
      {
        Sid       = "PassStackRoleToCloudFormation"
        Effect    = "Allow"
        Action    = ["iam:PassRole"]
        Resource  = aws_iam_role.scope_roles_stack[0].arn
        Condition = { StringEquals = { "iam:PassedToService" = "cloudformation.amazonaws.com" } }
      },
      {
        Sid      = "ReadScopeRoles"
        Effect   = "Allow"
        Action   = ["iam:GetRole", "iam:ListAttachedRolePolicies", "iam:ListRolePolicies"]
        Resource = local.scope_roles_lookup_arns
      },
      {
        Sid       = "EmptyScopeRolesBeforeDeletion"
        Effect    = "Allow"
        Action    = ["iam:DetachRolePolicy", "iam:DeleteRolePolicy"]
        Resource  = local.scope_roles_arn
        Condition = { StringEquals = { "aws:ResourceTag/managed-by" = local.scope_roles_managed_by } }
      },
      {
        Sid       = "OnlyTheScopeRoleTemplate"
        Effect    = "Deny"
        Action    = ["cloudformation:CreateStack"]
        Resource  = "*"
        Condition = { StringNotEquals = { "cloudformation:TemplateUrl" = local.scope_roles_template_url } }
      },
      {
        Sid       = "OnlyWithTheStackRole"
        Effect    = "Deny"
        Action    = ["cloudformation:CreateStack"]
        Resource  = "*"
        Condition = { StringNotEquals = { "cloudformation:RoleArn" = aws_iam_role.scope_roles_stack[0].arn } }
      },
      {
        Sid       = "NoStackTags"
        Effect    = "Deny"
        Action    = ["cloudformation:CreateStack"]
        Resource  = "*"
        Condition = { Null = { "aws:TagKeys" = "false" } }
      },
      {
        Sid    = "StacksAreNeverChanged"
        Effect = "Deny"
        Action = [
          "cloudformation:UpdateStack",
          "cloudformation:CreateChangeSet",
          "cloudformation:ExecuteChangeSet",
          "cloudformation:SetStackPolicy",
          "cloudformation:ContinueUpdateRollback",
          "cloudformation:RollbackStack",
          "cloudformation:TagResource",
          "cloudformation:UntagResource",
          "cloudformation:CreateStackSet",
          "cloudformation:CreateStackInstances",
          "cloudformation:UpdateStackSet",
          "cloudformation:UpdateStackInstances",
          "cloudformation:CreateGeneratedTemplate",
        ]
        Resource = "*"
      },
      {
        Sid    = "RolesAndPoliciesAreNeverWritten"
        Effect = "Deny"
        Action = [
          "iam:CreateRole",
          "iam:DeleteRole",
          "iam:UpdateRole",
          "iam:UpdateRoleDescription",
          "iam:TagRole",
          "iam:UntagRole",
          "iam:UpdateAssumeRolePolicy",
          "iam:PutRolePermissionsBoundary",
          "iam:DeleteRolePermissionsBoundary",
          "iam:AttachRolePolicy",
          "iam:PutRolePolicy",
          "iam:CreatePolicy",
          "iam:CreatePolicyVersion",
          "iam:SetDefaultPolicyVersion",
          "iam:DeletePolicy",
          "iam:DeletePolicyVersion",
          "iam:TagPolicy",
          "iam:UntagPolicy",
        ]
        Resource = "*"
      },
      {
        Sid       = "OnlyRolesTheTemplateCreated"
        Effect    = "Deny"
        Action    = ["iam:DetachRolePolicy", "iam:DeleteRolePolicy"]
        Resource  = "*"
        Condition = { StringNotEquals = { "aws:ResourceTag/managed-by" = local.scope_roles_managed_by } }
      },
    ]
  })

  tags = local.iam_default_tags
}

resource "aws_iam_role_policy_attachment" "permissions_scope_roles" {
  count = local.scope_roles_create ? 1 : 0

  role       = aws_iam_role.nullplatform_agent_permissions[0].name
  policy_arn = aws_iam_policy.nullplatform_scope_roles_policy[0].arn
}
