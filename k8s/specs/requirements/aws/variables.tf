variable "agent_role_arn" {
  description = "ARN of the primary nullplatform agent IRSA role allowed to assume this permissions role via sts:AssumeRole, and always a trusted principal of the role's trust policy. Defaults (when empty) to the conventional agent role for the cluster: arn:aws:iam::<account>:role/nullplatform-<cluster_name>-agent-role."
  type        = string
  default     = ""

  validation {
    condition     = var.agent_role_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:role/.+", var.agent_role_arn))
    error_message = "agent_role_arn must be empty (to use the derived default) or match arn:aws:iam::<account-id>:role/<role-name>"
  }
}

variable "additional_agent_role_arns" {
  description = "Extra IAM role ARNs allowed to assume this permissions role, appended to agent_role_arn in the trust policy. Defaults to none."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for arn in var.additional_agent_role_arns : can(regex("^arn:aws:iam::[0-9]{12}:role/.+", arn))])
    error_message = "each additional_agent_role_arns entry must match arn:aws:iam::<account-id>:role/<role-name>"
  }
}

variable "cluster_name" {
  description = "Name of the cluster where the agent runs. Used to derive default resource names."
  type        = string
}

variable "permissions_role_name" {
  description = "Override for the permissions IAM role name. Defaults to nullplatform_{cluster_name}_k8s_role."
  type        = string
  default     = ""
}

variable "policies_name_prefix" {
  description = "Override for the IAM policy name prefix. Defaults to nullplatform_{cluster_name}."
  type        = string
  default     = ""
}

variable "iam_create_role" {
  description = "Whether to create the permissions role and its policies. When false, the module produces no resources."
  type        = bool
  default     = true
}

variable "iam_resource_tags_json" {
  description = "Tags to apply to IAM resources created by this module."
  type        = map(string)
  default     = {}
}

variable "scope_roles_enabled" {
  description = "Let the permissions role ask CloudFormation for the IAM role of each scope (IAM.STACK of the scope configuration). The role is created by a fixed template with no permissions; the permissions role cannot create, tag or change roles, nor attach policies to them."
  type        = bool
  default     = false
}

variable "scope_roles_path" {
  description = "IAM path of the scope roles."
  type        = string
  default     = "/nullplatform/custom-scopes/"

  validation {
    condition     = can(regex("^/([A-Za-z0-9_+=,.@/-]+/)?$", var.scope_roles_path)) && var.scope_roles_path != "/"
    error_message = "scope_roles_path must start and end with / and cannot be the root path, e.g. /nullplatform/custom-scopes/"
  }
}

variable "scope_roles_name_prefix" {
  description = "Prefix of the scope roles: each one is named <prefix>-<scope id>, and so is the service account it trusts. Must match IAM.PREFIX of the scope configuration."
  type        = string
  default     = "nullplatform-scopes"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?$", var.scope_roles_name_prefix))
    error_message = "scope_roles_name_prefix must be lowercase letters, digits and inner hyphens, at most 42 characters"
  }
}

variable "scope_roles_boundary_arn" {
  description = "ARN of the permissions boundary every scope role carries. Required when scope_roles_enabled is true."
  type        = string
  default     = ""

  validation {
    condition     = var.scope_roles_boundary_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:policy/.+", var.scope_roles_boundary_arn))
    error_message = "scope_roles_boundary_arn must be empty or match arn:aws:iam::<account-id>:policy/<policy-name>"
  }
}

variable "scope_roles_oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider of the cluster whose service accounts the scope roles trust. Required when scope_roles_enabled is true."
  type        = string
  default     = ""

  validation {
    condition     = var.scope_roles_oidc_provider_arn == "" || can(regex("^arn:aws:iam::[0-9]{12}:oidc-provider/.+", var.scope_roles_oidc_provider_arn))
    error_message = "scope_roles_oidc_provider_arn must be empty or match arn:aws:iam::<account-id>:oidc-provider/<issuer>"
  }
}

variable "scope_roles_template_bucket" {
  description = "Name of an existing private S3 bucket, in the provider's region, where the scope role template is stored. No workload identity may write to it. Required when scope_roles_enabled is true."
  type        = string
  default     = ""
}
