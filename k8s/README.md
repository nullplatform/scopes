# Kubernetes Scope Configuration

This document describes all available configuration variables for Kubernetes scopes and their priority hierarchy.

## Configuration Hierarchy

Configuration variables follow a priority hierarchy:

```
1. Existing Providers - Highest priority
   - scope-configurations: Scope-specific configuration
   - container-orchestration: Orchestrator configuration
   - cloud-providers: Cloud provider configuration
   (If there are multiple providers, the order in which they are specified determines priority)
   ↓
2. Environment Variable (ENV VAR) - Allows override when no provider exists
   ↓
3. Default value - Fallback when no provider or env var exists
```

**Important Note**: The order of arguments in `get_config_value` does NOT affect priority. The function always respects the order: providers > env var > default, regardless of the order in which arguments are passed.

A provider only falls through when its value is missing or `null`. A boolean `false` is a value: it wins over later providers, env vars and the default.

## Configuration Variables

### Cluster

Configuration for Kubernetes cluster settings.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **K8S_NAMESPACE** | Kubernetes namespace where resources are deployed | `cluster.namespace` |
| **CREATE_K8S_NAMESPACE_IF_NOT_EXIST** | Whether to create the namespace if it doesn't exist | `cluster.create_namespace_if_not_exist` |

#### Namespace per nullplatform namespace

`K8S_NAMESPACE` (or `cluster.namespace`) may be a pattern instead of a fixed name. It uses the same `{.path}`
placeholders and engine as the resource naming patterns (`docs/resource-naming.md`), so it can read any context field:

| `K8S_NAMESPACE` / `cluster.namespace` | Kubernetes namespace |
|---|---|
| `nullplatform` | `nullplatform`: every scope in one namespace (default) |
| `{.namespace.slug}` | `payments`: one per nullplatform namespace |
| `{.account.slug}-{.namespace.slug}` | `acme-payments`: for clusters shared by several accounts |
| `{.namespace.slug}-{.scope.dimensions.environment}` | `payments-production`: one per environment |

Each placeholder must point at a single value (`{.scope.dimensions.environment}`, not `{.scope.dimensions}`), fixed
text goes before the first placeholder or after the last one, and the rendered name must be a valid Kubernetes
namespace name. The namespace is created on first use when `CREATE_K8S_NAMESPACE_IF_NOT_EXIST` is true, labeled
`nullplatform=true`. Nothing is copied into it: image pull secrets, the traffic manager ConfigMap or any other object the
scopes need there come from a workflow override (`OVERRIDES_PATH`) or from the cluster's own tooling.

A pattern never renders a namespace a scope must not run in: `default`, `kube-*`, the gateway namespace
(`GATEWAY_NAMESPACE`), those of the additional gateways and, when the agent runs in the cluster, its own namespace are
refused. A rendered namespace that already exists is reused only if it carries the label `nullplatform=true`; label one
created by hand with `kubectl label namespace <name> nullplatform=true`.

A scope that already has objects in the cluster stays in their namespace (`utils/resolve_k8s_namespace`) if that
namespace is trusted: the configured fixed name, the default `nullplatform`, or one labeled `nullplatform=true`. Labels
prove nothing (anyone who can create an object can set them), so objects in other namespaces are ignored when a trusted
one has the scope's objects, the action fails when several trusted namespaces have them, and it fails when only
untrusted ones do. After changing a fixed namespace, label the old one so its scopes keep working, `default` included.

Finding a scope's objects lists deployments, services, cronjobs and jobs in every namespace. If the agent cannot, a
fixed namespace is used as configured; with a pattern the action fails instead of rendering a new namespace for an
existing scope. Diagnose still runs when the namespace is refused, in the namespace of the scope's pods. Kubernetes
namespaces are never deleted.

### Networking

#### General

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **DOMAIN** | Public domain name for the application | `networking.domain_name` |
| **PRIVATE_DOMAIN** | Private domain name for internal services | `networking.private_domain_name` |
| **USE_ACCOUNT_SLUG** | Whether to use account slug as application domain | `networking.application_domain` |
| **DNS_TYPE** | DNS provider type (route53, azure, external_dns) | `networking.dns_type` |

#### AWS Route53

Configuration specific to AWS Route53 DNS provider. Visible only when `dns_type` is `route53`.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **ALB_NAME** (public) | Public Application Load Balancer name | `networking.balancer_public_name` |
| **ALB_NAME** (private) | Private Application Load Balancer name | `networking.balancer_private_name` |
| **ALB_RECONCILIATION_ENABLED** | Whether ALB reconciliation is enabled | `networking.alb_reconciliation_enabled` |
| **ALB_ROUTE53_LOOKUP_ENABLED** | Whether the scope reuses the ALB its Route53 record points to (default `true`); when off, it reuses the ALB of its existing ingress | `networking.alb_route53_lookup_enabled` |

#### Azure DNS

Configuration specific to Azure DNS provider. Visible only when `dns_type` is `azure`.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **HOSTED_ZONE_NAME** | Azure DNS hosted zone name | `networking.hosted_zone_name` |
| **HOSTED_ZONE_RG** | Azure resource group containing the DNS hosted zone | `networking.hosted_zone_rg` |
| **AZURE_SUBSCRIPTION_ID** | Azure subscription ID for DNS management | `networking.azure_subscription_id` |
| **RESOURCE_GROUP** | Azure resource group for cluster resources | `networking.resource_group` |

**Note:** These variables are obtained from the `scope-configurations` provider and exported for use in Azure DNS workflows.

#### Gateways

Gateway configuration for ingress traffic routing.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **PUBLIC_GATEWAY_NAME** | Public gateway name for ingress | `networking.gateway_public_name` |
| **PRIVATE_GATEWAY_NAME** | Private/internal gateway name for ingress | `networking.gateway_private_name` |
| **GATEWAY_NAMESPACE** | Namespace of the public and private gateways (default `gateways`). Also read from `gateway.namespace` in the container-orchestration provider | `networking.gateway_namespace` |
| _additional public gateways_ | Extra gateways the HTTPRoute of public scopes is attached to, as a list of `{"name", "namespace"}` (namespace defaults to the gateway namespace). Also read from `gateway.additional_public_gateways` in the container-orchestration provider | `networking.additional_public_gateways` |
| _additional private gateways_ | Same as above, for private scopes | `networking.additional_private_gateways` |
| **GATEWAY_EXTERNAL_IP** | Address published in DNS instead of the one detected from the cluster. Set it when a NAT/VIP device fronts the gateway, so records carry the externally reachable address rather than the internal one. An IPv4 value yields an A record, a hostname a CNAME. | _environment variable_ |

**Note:** `GATEWAY_EXTERNAL_IP` is read straight from the agent's environment, not from the
`scope-configurations` provider, and only applies to the `external_dns` DNS type. Left unset,
the address is auto-detected from the Gateway or its Service, which is correct whenever no
address translation sits in front of the cluster.

Every gateway the HTTPRoute references must exist before it is applied, and the deployment
waits until each of them reports `Accepted` and `ResolvedRefs`. DNS records keep pointing at
the main gateway only. The agent needs `get` on `gateways` in every namespace configured.

### Deployment

#### General

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **DEPLOY_STRATEGY** | Deployment strategy (rolling or blue-green) | `deployment.deployment_strategy` |
| **DEPLOYMENT_MAX_WAIT_IN_SECONDS** | Maximum wait time for deployments (seconds) | `deployment.deployment_max_wait_seconds` |
| **PRESTOP_SLEEP_MODE** | preStop wait before SIGTERM: `exec` (default, `/bin/sleep` in the image) or `native` (kubelet sleep action, works on images without `/bin/sleep`; every node must run Kubernetes >= 1.30) | `deployment.prestop_sleep_mode` |
| **TRAFFIC_PROXY** | What carries a scope's HTTP traffic and metrics: `nginx` (default, traffic-manager sidecar in every pod) or `istio` (no sidecar; the Istio gateway access log feeds the logs-controller, which needs `ISTIO_ACCESS_LOGS_ENABLED`). Additional ports run without their sidecars and only the main port gates readiness. Not supported with `GATEWAY_TYPE=aro_cluster` | `deployment.traffic_proxy` |
| **KUBECTL_DELETE_TIMEOUT_SECONDS** | Maximum time a `kubectl delete` waits for the objects to be gone, finalizers included (seconds, default `300`). When it runs out, the deletion is logged as failed instead of hanging the workflow | - |

#### Traffic Manager

Configuration for the traffic manager sidecar container.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **TRAFFIC_CONTAINER_IMAGE** | Traffic manager sidecar container image | `deployment.traffic_container_image` |
| **TRAFFIC_MANAGER_CONFIG_MAP** | ConfigMap name with custom traffic manager configuration | `deployment.traffic_manager_config_map` |

#### Pod Disruption Budget

Configuration for Pod Disruption Budget to control pod availability during disruptions.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **POD_DISRUPTION_BUDGET_ENABLED** | Whether Pod Disruption Budget is enabled | `deployment.pod_disruption_budget_enabled` |
| **POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE** | Maximum number or percentage of pods that can be unavailable | `deployment.pod_disruption_budget_max_unavailable` |

#### Manifest Backup

Configuration for backing up Kubernetes manifests.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **MANIFEST_BACKUP_ENABLED** | Whether manifest backup is enabled | `deployment.manifest_backup_enabled` |
| **MANIFEST_BACKUP_TYPE** | Backup storage type | `deployment.manifest_backup_type` |
| **MANIFEST_BACKUP_BUCKET** | S3 bucket name for storing backups | `deployment.manifest_backup_bucket` |
| **MANIFEST_BACKUP_PREFIX** | Prefix path within the bucket | `deployment.manifest_backup_prefix` |

### Security

#### Image Pull Secrets

Configuration for pulling images from private container registries.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **IMAGE_PULL_SECRETS_ENABLED** | Whether image pull secrets are enabled | `security.image_pull_secrets_enabled` |
| **IMAGE_PULL_SECRETS** | List of secret names to use for pulling images | `security.image_pull_secrets` |

#### IAM

AWS IAM configuration for Kubernetes service accounts.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **IAM_ENABLED** | Whether IAM integration is enabled | `security.iam_enabled` |
| **IAM_PREFIX** | Prefix for IAM role names | `security.iam_prefix` |
| **IAM_POLICIES** | List of IAM policies to attach to the role | `security.iam_policies` |
| **IAM_BOUNDARY_ARN** | ARN of the permissions boundary policy | `security.iam_boundary_arn` |

The `IAM` block in `values.yaml` also accepts:

- `PREFIX` as a pattern rendered by the resource naming engine, e.g. `{.account.slug}-{.namespace.slug}`; the role and its service account are named `<rendered prefix>-<scope id>`. A prefix without `{` is used as is. A scope that already has a service account keeps its name if its role is tagged with the scope id. See `k8s/docs/resource-naming.md`.
- `MODE`: `irsa` (default) trusts the cluster's OIDC provider and annotates the service account with the role ARN; `pod_identity` trusts EKS Pod Identity and creates a pod identity association for the scope's service account. The cluster needs the EKS Pod Identity Agent, and the agent role needs `eks:CreatePodIdentityAssociation`, `eks:ListPodIdentityAssociations`, `eks:DeletePodIdentityAssociation`, `eks:TagResource` and `iam:PassRole` on the role path (`PATH`). The mode applies to scopes created after it changes; recreate a scope to move it to the other mode.
  - `gke` creates only a Kubernetes service account for GKE Workload Identity, in the scope's namespace. It makes no AWS calls, creates no IAM role and adds no annotation; `PREFIX`, `ROLE`, `PATH` and `TAGS` are ignored. The service account belongs to the application and environment, not to the scope: it is named `np-<application id>-<environment>`, where the environment is the value of the scope dimension named by `IAM.DIMENSION` (default `environment`), lowercased (application 42 in `Pre-Prod` gives `np-42-pre-prod`). `IAM.DIMENSION` must be the same as the `identity_dimension` of the services that grant access to the service account (such as `services-gcp-cloud-storage`), or they will grant it to a name no scope uses. The value is never rewritten or truncated, so two environments never share a name: a scope fails if it lacks that dimension, if the lowercased value is not a DNS-1123 label (letters, digits and inner hyphens) or if the name passes 63 characters. The service account is labelled with `application_id` and `environment` (the lowercased dimension value, whatever `IAM.DIMENSION` is), and an existing one with that name is reused only if both labels match the scope. Every scope of the application in that environment applies the same service account and runs its pods under it, so a service can grant access to the name when it is linked, before the scope exists. Deleting a scope deletes the service account only when no other scope of the application with the same dimension value is left: the agent lists the application's scopes with `np scope list --application-id <id>` (so it needs permission to list them) and counts every scope, of any type, that is not `deleted` or `deleting`. The nullplatform API is the source, not the cluster, because a scope that was never deployed has nothing in the cluster yet still needs the service account. If the list fails or cannot be read, a listed scope has no dimensions, or the service account carries other `application_id`/`environment` labels, the service account is kept and a warning is logged. The deployment runs its pods under that service account, and whoever needs GCP access grants roles to the principal `principal://iam.googleapis.com/projects/<project number>/locations/global/workloadIdentityPools/<project id>.svc.id.goog/subject/ns/<namespace>/sa/<service account>`. Workload Identity must be enabled on the cluster and node pool. `k8s_modifiers` labels named `application_id` or `environment` are left out of this service account, so they cannot change whom it belongs to. A deployment's delete never deletes it, and a deployment fails if it cannot apply it. The agent needs `get`, `create`, `patch` and `delete` on `serviceaccounts` in the scopes' namespaces, for the scope workflows and for deployments. The scope list reads up to 30 pages of 200 scopes (`--all` with the CLI's default `--max-pages`), so an application with more than 6,000 scopes is not supported; a scope created between that list and the delete of the last other scope runs without the service account until its first deployment, which creates it again. A scope created in `irsa` or `pod_identity` and deleted after the mode changes to `gke` leaves its IAM role behind, its `<prefix>-<scope id>` service account and, with `pod_identity`, its pod identity association; delete them by hand.
  - Turning `gke` on with existing scopes: a scope keeps the package revision it was created with, so it gets `gke` after a rollout of the new version (Platform settings, scope specification, Versions, Rollouts) and its next deployment. That deployment creates `np-<application id>-<environment>` if it is missing (same rules and labels as the scope's create) and applies it before the pods, so the pods switch from the service account they ran under (`default`, or the `irsa`/`pod_identity` one) to it. Scopes created after the rollout get it right away. Before the rollout, check that every scope of the application has the `IAM.DIMENSION` dimension with a DNS-1123 value: after it, a scope without one fails every deployment workflow, delete and rollback included, until the dimension is fixed.
- `PATH`: the IAM path the role is created under, e.g. `/nullplatform/apps/`. It must start and end with `/`; the default is `/nullplatform/custom-scopes/`. It applies to roles created after it changes.
- `TAGS`: additional tags for the role (and the pod identity association). A value with `{` is a pattern rendered by the same engine; any other value is used as is. A key that nullplatform already sets (`scope_id`, `application`, a dimension, …) is rejected.

#### Assuming an IAM role for AWS operations

By default the scope's AWS CLI calls (IAM, ELBv2, Route53, S3, CloudWatch) use
the agent's own credentials. To run them under a dedicated IAM role per account,
configure the nullplatform **AWS IAM provider** (`aws-iam-configuration`) with an
`iam_role_arns.arns` entry whose `selector` is `containers`:

```hcl
attributes = {
  iam_role_arns = {
    arns = [
      { selector = "containers", arn = "arn:aws:iam::<account>:role/<role>" }
    ]
  }
}
```

Resolution precedence (first non-empty wins):

1. `CONTAINERS_ASSUME_ROLE_ARN` environment variable (explicit override).
2. AWS IAM provider entry matching the selector (`CONTAINERS_ASSUME_ROLE_SELECTOR`, default `containers`).
3. `CONTAINERS_ASSUME_ROLE_ARN_DEFAULT` environment variable.
4. None configured → the agent's credentials are used (no role assumed).

The IAM provider is resolved **for the scope's dimensions** by the platform: it
is read from `CONTEXT.providers["identity-access-control"]`, which the engine
populates with the most-specific provider config whose `dimensions` are a subset
of the scope's dimensions (the empty-dimension config is the default). The
selector is then matched within that already-resolved config. For this to work,
`identity-access-control` must be listed under `provider_categories` in
`values.yaml`. This lets different dimensions map to different assumable roles
using the same matching the rest of the platform uses.

The target role's trust policy must allow the agent's role to call
`sts:AssumeRole`.

This step runs only on EKS (`K8S_FLAVOR` = `eks` or unset); on other flavors
(AKS, ARO) it is skipped and `CONTAINERS_ASSUME_ROLE_ARN` is ignored.

#### Using an Azure managed identity for Azure operations (AKS)

On AKS (`K8S_FLAVOR=aks`), the scope's Azure calls (Azure DNS records) use the
agent's Service Principal credentials by default. To run them as a dedicated
managed identity per dimension instead, with no client secret, configure the
nullplatform **Azure identity provider** (`azure-identity-configuration`) with a
`managed_identities.identities` entry whose `selector` is `containers`:

```hcl
attributes = {
  managed_identities = {
    identities = [
      { selector = "containers", client_id = "<managed identity client id>" }
    ]
  }
}
```

Resolution precedence (first non-empty wins):

1. `CONTAINERS_AZURE_CLIENT_ID` environment variable (explicit override).
2. Azure identity provider entry matching the selector (`CONTAINERS_AZURE_IDENTITY_SELECTOR`, default `containers`).
3. `CONTAINERS_AZURE_CLIENT_ID_DEFAULT` environment variable.
4. None configured → the agent's credentials are used.

Until the `azure-identity-configuration` provider type is available in Platform
Settings, the environment variables (`CONTAINERS_AZURE_CLIENT_ID`,
`CONTAINERS_AZURE_CLIENT_ID_DEFAULT`) are the way to configure this.

> **Warning:** once the Service Principal client secret is removed from the
> agent, every dimension needs a resolved identity (a provider entry or
> `CONTAINERS_AZURE_CLIENT_ID_DEFAULT`) — otherwise Azure DNS calls for that
> dimension have no credentials to use.

The provider is resolved for the scope's dimensions exactly like the AWS IAM
provider above. When an identity is resolved, the `azure identity` workflow step
exports `AZURE_CLIENT_ID`, clears `AZURE_CLIENT_SECRET` and performs one token
exchange to verify the setup before any Azure resource is touched.

Requirements:

- The agent and its worker pods carry the label `azure.workload.identity/use: "true"`
  (`azure_workload_identity = true` on the `nullplatform/agent` tofu module).
- The managed identity has a federated identity credential trusting the cluster's
  OIDC issuer and the subject `system:serviceaccount:<agent namespace>:<agent service account>`.
- The managed identity holds the roles the scope needs (e.g. `DNS Zone Contributor`
  on the DNS zone).

#### Service Account

Runs the scope's pods with a dedicated Kubernetes ServiceAccount, without AWS IAM. Useful when workloads
authenticate to the cluster identity (e.g. Vault Kubernetes auth) and each application needs its own identity.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **SERVICE_ACCOUNT_ENABLED** | Whether the scope runs with its own ServiceAccount: `true` or `false`, case-insensitive (default `false`; any other value fails scope create/update and deployments, and other actions warn and treat it as `false`) | `security.service_account_enabled` |
| **SERVICE_ACCOUNT_NAME_TEMPLATE** | Name of the ServiceAccount, accepts [placeholders](#placeholders) (default `${np.application_slug}-${np.scope_id}`) | `security.service_account_name` |

- The resolved name must be a valid DNS-1123 subdomain (dot-separated labels of lowercase alphanumerics or `-`, each starting and ending alphanumeric, at most 253 characters); otherwise scope create/update and deployments fail (see [placeholders](#placeholders) for other actions).
- It is mutually exclusive with IAM (the `IAM` env var or, when it is unset, `security.iam_enabled`): enabling both fails scope create/update when the scope context is built, before any step runs (so no IAM role is created), and fails deployments. Rollback, switch traffic, finalize and deletes only warn and keep the IAM service account, so enabling both never blocks them.
- **Ownership.** The scope manages a ServiceAccount only if it carries the label `scope_id` equal to the scope's id.
  - Labeled with another scope's id: scope create/update and deployments fail, naming the owning scope.
  - Without the `scope_id` label: it is used as-is, with a warning, and is never modified or deleted. This lets you bring your own ServiceAccount by pre-creating it.
  - Missing: the scope creates it with its `scope_id` label, so it owns it and removes it on scope delete.
- Include `${np.scope_id}` (or another part unique per scope) in the name, unless several scopes deliberately share a pre-created, unlabeled ServiceAccount.
- The agent reads the ServiceAccount before creating or deleting it, so it needs `get` on `serviceaccounts` in the scope namespace; verify your agent's ClusterRole grants it. If the read fails, scope create/update and deployments fail; a scope delete warns, leaves the ServiceAccount in place and continues.
- **Limitations.** Changing the name template or disabling the feature does not remove the ServiceAccount created earlier; it stays in the cluster as an orphan until removed manually or through your IaC.

#### Vault

HashiCorp Vault configuration for secrets management.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **VAULT_ADDR** | Vault server address | `security.vault_address` |
| **VAULT_TOKEN** | Vault authentication token | `security.vault_token` |

### Advanced

Advanced configuration options.

| Variable | Description | Scope Configuration Property |
|----------|-------------|------------------------------|
| **K8S_MODIFIERS** | JSON string with dynamic modifications to Kubernetes objects. Supports [placeholders](#placeholders) | `object_modifiers` |
| **TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER** | `true` makes log and metric reads fail for a scope with no deployments, services, cronjobs or jobs in this cluster, so in an organization with several clusters an empty answer from the wrong one does not hide the real one. Set it on every agent. Needs the agent to list those kinds in all namespaces; if it cannot, the read goes on with a warning. Default `false` | _environment variable_ |

#### Placeholders

Every string value in `object_modifiers` (and the ServiceAccount name template) can reference scope data with `${np.<key>}`.
Only values are expanded, never object keys. The API also stores each dotted key (`vault.hashicorp.com/role`) as a nested copy split on the dots; that copy is dropped from `annotations`, `labels` and `nodeselector` before expansion. `<key>` is one of the names below, made of letters, digits, `_`, `.` and `-`.
Placeholders in `object_modifiers` are resolved when the scope context is built; the ServiceAccount name template is only evaluated when `service_account_enabled` is `true`.

A placeholder is unresolved when its key is unknown, its value is null or empty (e.g. a dimension the scope does not have), or it is malformed (`${np.}`, `${np.bad key}`, a missing `}`).

- **Strict** (scope create/update, deployment initial and blue-green): an unresolved placeholder, an invalid ServiceAccount name, an invalid `service_account_enabled` value or a non-string value under `annotations`, `labels` or `nodeselector` fails the workflow instead of rendering an empty or literal value.
- **Tolerant** (every other action: scope delete, deployment delete, rollback, switch traffic, finalize, ...): resolvable placeholders are expanded and every `object_modifiers` entry whose value still holds an unresolved placeholder is dropped, with one warning naming the dropped paths. A map entry drops its key; anything inside a list drops the whole list (e.g. all of `tolerations`), since a list element missing a field can match more than intended. Non-string values under `annotations`, `labels` or `nodeselector` are dropped with a warning. If the placeholders cannot be evaluated at all, every entry holding `${np.` is dropped and the rest is kept (and if even that fails, `object_modifiers` is ignored for the action). A literal `${np.` never reaches a live object. These actions only apply routing objects (labels and annotations); the pod specs they render are only deleted. An unresolvable ServiceAccount name disables the per-scope ServiceAccount for that action, so a scope delete leaves it in place.

The mode is chosen by `STRICT_PLACEHOLDERS` (`true` or `false`, case-insensitive; any other value fails the step), which the built-in workflows set to `true` on the build context step of scope create and deployment initial (scope update and blue-green inherit it by including those workflows). A custom workflow or override that replaces that step must set it too to keep failing fast; without it the step is tolerant.

| Placeholder | Value |
|-------------|-------|
| `${np.account_slug}` | Account slug |
| `${np.namespace_slug}` | nullplatform namespace slug |
| `${np.application_slug}` | Application slug |
| `${np.repository_name}` | Last segment of the application repository URL, without `.git` (HTTPS or `git@host:org/repo.git`) |
| `${np.scope_slug}` | Scope slug |
| `${np.scope_id}` | Scope id |
| `${np.k8s_namespace}` | Kubernetes namespace the scope is deployed to |
| `${np.dimension.<key>}` | Value of the scope dimension `<key>` (e.g. `${np.dimension.environment}`) |

Only the literal `${np.` prefix is expanded, so Go templates used by annotations (`{{ with secret ... }}`) are left untouched.

Example: per-application annotations for the Vault Agent Injector. With a per-scope [Service Account](#service-account), the pods authenticate with their ServiceAccount token.

```json
{
  "deployment": {
    "annotations": {
      "vault.hashicorp.com/agent-inject": "true",
      "vault.hashicorp.com/role": "apps",
      "vault.hashicorp.com/agent-inject-containers": "application",
      "vault.hashicorp.com/agent-inject-secret-secrets": "kv/data/${np.dimension.environment}/${np.namespace_slug}/${np.application_slug}/secrets"
    }
  }
}
```

## Create Form Variables

These variables change the scope's create form, not its workflows. They are read by gomplate when `specs/service-spec.json.tpl` is rendered: pass them in `template_env_vars` of tofu-modules' `scope_definition`, or export them before running `./configure`. A published package (`np-containers`) renders its spec once, without them, so they do not apply to it.

| Variable | Description | Default |
|----------|-------------|---------|
| **DEFAULT_VISIBILITY** | Visibility preselected for new scopes: `public` or `internal` (`private` is an alias of `internal`) | `internal`, or the only option left by `VISIBILITY_OPTIONS` |
| **VISIBILITY_OPTIONS** | Comma-separated visibility options the form offers: `public` and `internal` (labeled "Internet" and "Private" by default); `private` is an alias of `internal`. With a single option the form shows no Visibility selector and new scopes get that option | `public,internal` |
| **VISIBILITY_PUBLIC_LABEL** | Label of the `public` option in the form. Only the text changes: the scope is still stored as `public` | `Internet` |
| **VISIBILITY_INTERNAL_LABEL** | Label of the `internal` option in the form. Only the text changes: the scope is still stored as `internal` | `Private` |

All are trimmed, and an empty value means the default. `DEFAULT_VISIBILITY` and `VISIBILITY_OPTIONS` are case-insensitive; the labels are shown as written (`scope_definition` does not accept a single quote in any value). A label only shows when the form offers both options. The render fails on an unknown value, on a `VISIBILITY_OPTIONS` with no option left, or on a `DEFAULT_VISIBILITY` that `VISIBILITY_OPTIONS` does not offer. The spec's schema keeps accepting both values, so existing scopes stay valid whatever `VISIBILITY_OPTIONS` says. For example, to create only scopes reachable through the private gateway, with no Visibility selector in the form:

```hcl
template_env_vars = {
  VISIBILITY_OPTIONS = "internal"
}
```

Or, to keep both options and rename the private one:

```hcl
template_env_vars = {
  VISIBILITY_INTERNAL_LABEL = "Internal"
}
```
