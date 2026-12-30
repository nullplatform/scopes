# Resource Naming

The k8s scope names every Kubernetes object it creates — `Deployment`, `Service`, `HPA`, `PodDisruptionBudget`, `Secret`, `CronJob`, `Ingress`/`HTTPRoute` — from a `NAMING_STRATEGY` chosen per scope. All object names are resolved once per run in `k8s/naming/resolve_names` (`np_naming_resolve`) and written onto `.names.*` in `CONTEXT`, so every template and every operational script (pause/resume autoscaling, restart pods, kill instance, scale deployments) reads names from the same place instead of constructing them independently.

Operational scripts that need to find an *already-running* object (an HPA, a Deployment) never reconstruct its name either — they look it up by the `deployment_id` label with `np_naming_lookup`, so a lookup keeps working across strategies and across a scope migrated from one strategy to another.

## Strategies

Set the strategy via the `container-orchestration` or `scope-configurations` provider's `naming.strategy`, or the `NAMING_STRATEGY` env var. Provider values win over the env var; both win over the default.

### `ids` (default)

Names objects from raw scope and deployment ids, exactly as the scope has always done. No behavior changes for existing scopes.

```
deployment:     d-123456-789012
hpa:            hpa-d-123456-789012
scope_ingress:  k-8-s-production-123456-internet-facing
```

### `qualified`

Names objects from the application and scope slugs plus the numeric id, so an object's name says what it is instead of just carrying an opaque id.

```
deployment:     checkout-api-production-789012
service:        checkout-api-production-789012
hpa:            checkout-api-production-789012
pdb:            checkout-api-production-789012
cronjob:        checkout-api-production-789012
secret:         checkout-api-production-789012
secret_files:   checkout-api-production-789012-files
scope_ingress:  checkout-api-production-123456
```

Every deployment-level object shares one name. This is safe because a Kubernetes name only has to be unique per (namespace, kind), not globally: a Deployment, a Service, an HPA, a PodDisruptionBudget, a CronJob and a Secret can all share one name without colliding, since each is a different kind.

The one exception is the pair of Secrets a scope creates: `secret.yaml.tpl` and `secret-files.yaml.tpl` are both `kind: Secret`, so `secret_files` keeps its `-files` suffix — dropping it would make the two collide. Per-port Services and Ingresses keep their `-http-<port>`/`-grpc-<port>` suffix for the same reason: the main Service and an additional-port Service are both `kind: Service`.

Deployment names use `{.application.slug}-{.scope.slug}-{.deployment.id}`; scope-level names (ingress, HTTPRoute, cert) use `{.application.slug}-{.scope.slug}-{.scope.id}`. Long slugs are trimmed evenly to fit the naming budget — the numeric id is never trimmed.

### `custom`

Same rendering engine as `qualified`, but the patterns themselves come from configuration: `naming.deployment_pattern` and `naming.scope_pattern` on the `container-orchestration` or `scope-configurations` provider. Each `{...}` segment is a jq path evaluated against the run's `CONTEXT`, so a pattern can reach any field visible there — including capabilities and other metadata, not just the fixed set below.

```
naming.deployment_pattern: "{.namespace.slug}-{.application.slug}-{.deployment.id}"
deployment:                  payments-checkout-api-789012
```

A custom pattern should contain its discriminant in the canonical dotted form — `{.deployment.id}` for the deployment pattern, `{.scope.id}` for the scope pattern — since without a unique id, a new deployment would overwrite the previous one's objects. When the discriminant is present, anywhere in the pattern, it is rendered exactly as written. When it is absent, it is appended (`-{.deployment.id}` or `-{.scope.id}`) as a fixed segment that is never trimmed, and a line on stderr reports the append and the effective pattern used — this never fails silently. Placeholders must be separated by a single hyphen; any other literal between two placeholders is rejected, as is a pattern whose fixed literals and ids leave fewer than 3 characters for each remaining slug.

Only dotted field access and bracketed quoted keys are accepted inside `{...}` — roughly `.foo.bar` or `.foo["bar-baz"]` — never arbitrary jq (no pipes, filters or variable bindings). The path is rejected before it is ever evaluated, since it is interpolated into a jq program.

## Fixed versus flexible

Whether a resolved value is trimmed to fit the naming budget is decided by the value, not by the path: **a resolved value matching `^[0-9]+$` is fixed and never trimmed; everything else is flexible** and shrinks evenly with the other flexible segments when the pattern is too long. This needs no extra syntax because nullplatform ids are numeric and slugs cannot be — a Kubernetes name must start with a letter, so a slug is never all digits.

```
{.application.slug}-{.scope.slug}-{.deployment.id}
```

Here `{.application.slug}` and `{.scope.slug}` are flexible; `{.deployment.id}` is fixed because `deployment.id` resolves to a number.

## Naming budget

| Object family | Budget | Configured via |
|---|---|---|
| Deployment-scoped names (Deployment, HPA, PDB, Secret, CronJob) | 46 characters by default | `NAMING_MAX_LENGTH` env var, or `naming.max_length` on the `container-orchestration`/`scope-configurations` provider |
| Scope-scoped names (Ingress, HTTPRoute, serving cert) | 52 characters, fixed | not configurable |
| Cluster-local URL name (`names.stable_service`) | 63 characters, no id appended | Scope form's Cluster-local URL name ([service-to-service.md](service-to-service.md)) |

The deployment budget defaults to 46 rather than Kubernetes' 63-character object-name limit because the platform appends a further suffix to derive the ReplicaSet and Pod names (`-<replicaset-hash>-<pod-hash>`, up to 17 characters) — a Deployment name that used the full 63 characters would produce Pod names Kubernetes rejects.

## Existing scope objects are never renamed

Switching a scope's `NAMING_STRATEGY` (or editing a `custom` pattern) does not rename objects that already exist, in either direction. Before computing a scope-scoped name, every strategy looks for an existing Ingress or HTTPRoute carrying the scope's `scope_id` label (`np_naming_discover_scope`); if one is found, its name is kept as-is instead of being recomputed. Per-port Ingresses are frozen the same way, matched by their `-<type>-<port>` suffix (`np_naming_discover_port`), so a live object is recognised whatever generation of names it was created under.

The cluster-local URL name is frozen the same way, from the Service labelled `nullplatform.io/stable-service=true` and the scope's `scope_id`. Its internal HTTPRoutes end in `-http-<port>`, so discovery never takes them for the scope's main HTTPRoute.

`ids` adopts a discovered name only when that name is not one the `ids` formula itself would produce. The `ids` name ends in the scope's visibility, so a scope that switches between `internal` and `internet-facing` still gets the new name, as it does today; what the freeze preserves is a name inherited from `qualified` or `custom`.

This asymmetry is deliberate and only applies to scope-scoped names. Deployment-scoped names (Deployment, Service, HPA, PDB, Secret, CronJob) for a *newly created* deployment are always computed fresh from the current strategy — a deployment already gets a new set of objects per deployment, so there is nothing to freeze there.

The blue deployment during a rollback or during finalize's cleanup is the one exception: `np_naming_apply_to_context` (used by `build_blue_deployment` and `rollback_traffic`) discovers the blue's live object names by `deployment_id` label instead of recomputing them from whatever strategy is active now, falling back to the `ids` formula only when discovery finds nothing. Without this, a blue created under one strategy and rolled back to after a strategy change would route traffic to, or try to delete, an object that was never created.

## Namespace pattern

The same engine names the Kubernetes namespace a scope runs in when the configured namespace (`cluster.namespace` on the `container-orchestration` or `scope-configurations` provider, or `K8S_NAMESPACE`) is a pattern instead of a fixed name. A Kubernetes namespace name cannot contain `{`, so a value without one is used as is.

```
cluster.namespace: "{.namespace.slug}"                                  # payments
cluster.namespace: "{.account.slug}-{.namespace.slug}"                  # acme-payments
cluster.namespace: "{.namespace.slug}-{.scope.dimensions.environment}"  # payments-production
```

It follows the pattern rules above (placeholders separated by a single hyphen, a slug first) with a 63-character budget, and no discriminant is appended: a namespace is shared by the scopes it groups. Every placeholder must resolve to a single value (`{.scope.dimensions}` is an object) and the rendered name must be a valid Kubernetes namespace name. It must not be a reserved namespace (`default`, `kube-*`, the gateways' including additional gateways, and the agent's when it runs in the cluster), and an existing one must carry `nullplatform=true`. A scope that already has objects in the cluster keeps their namespace, whatever the configured value says now, provided it is the configured fixed namespace, the default `nullplatform`, or carries `nullplatform=true` (`k8s/utils/resolve_k8s_namespace`); see the namespace section of `k8s/README.md`.

## IAM role name and tags

When the scope creates an IAM role (`IAM.ENABLED`), `IAM.PREFIX` may be a pattern too. The role and its Kubernetes service account are named `<rendered prefix>-<scope id>`: the prefix is trimmed to fit IAM's 64-character limit and the scope id is never trimmed. A prefix without `{` is used as is, exactly as before.

```
IAM.PREFIX: "{.account.slug}-{.namespace.slug}"   # acme-payments-123456
```

Without `IAM.ENABLED` there is no role, but the scope's service account is named the same way, so turning IAM on keeps it: `<rendered prefix>-<scope id>`, or `nullplatform-scope-<scope id>` without `IAM.PREFIX`.

A scope whose service account already exists keeps its name, as long as the IAM role with that name is tagged with the scope's id, so renaming a slug or changing the prefix never orphans the role (`k8s/utils/resolve_iam_role_name`). With `IAM.MODE: gke` there is no role and `IAM.PREFIX` is ignored: the service account is shared by the application's scopes in an environment and named `np-<application id>-<environment>` from the scope dimension named by `IAM.DIMENSION` (default `environment`, must match the service's `identity_dimension`), lowercased; a value that is not a DNS-1123 label, or a name over 63 characters, fails instead of being rewritten (see `k8s/README.md`).

Values in `IAM.TAGS` with a `{` are rendered by the same engine, with the same rules: lowercase, placeholders separated by a single hyphen, starting with a letter. A value without `{` is used as is.

## Known limitations

scheduled_task's `cronjob.*` metrics (`execution_count`, `success_count`, `failure_count`, `cpu_usage`, `memory_usage`) match Prometheus series by parsing the scope id back out of the job/pod name with a `job-${SCOPE_ID}-.*` regex. Under `qualified` or `custom`, job and pod names carry the application and scope slugs instead of that fixed shape, so the regex stops matching and these metrics return no data.

Discovery identifies the scope's main object as the one labelled object that is not per-port shaped. A scope that already carries more than one such object — orphans left by a strategy change made before freezing existed — has no way to say which is authoritative, and the first one the API server returns is kept.

Resolving a scope's existing object name lists both `ingress` and `httproute` in the target namespace. An installation whose agent RBAC has been narrowed by hand, instead of using the reference role, must allow listing both kinds or discovery fails. The reference RBAC in `agent/configure_cluster` already does.

## Implementation Map

- Name resolution engine, strategies and discovery: `k8s/naming/resolve_names`
- Wired into scope context: `k8s/scope/build_context` (look for `np_naming_resolve`)
- Wired into deployment context (blue discovery): `k8s/deployment/build_context` (look for `np_naming_discover_blue`)
- Label-based lookups used by operational scripts: `k8s/scope/pause_autoscaling`, `k8s/scope/resume_autoscaling`, `k8s/scope/set_desired_instance_count`, `k8s/deployment/scale_deployments`, `k8s/deployment/kill_instance`, `k8s/deployment/wait_deployment_active`
- Example `NAMING_STRATEGY` and `K8S_NAMESPACE` configuration: `k8s/values.yaml`
- Namespace resolution: `k8s/utils/resolve_k8s_namespace`

## Tests

- `k8s/naming/tests/golden.bats` renders all fifteen templates under the default `ids` strategy and diffs them byte-for-byte against a captured baseline, so a naming change can never silently alter today's names.
- `k8s/naming/tests/resolve.bats` and `k8s/naming/tests/trim.bats` cover the `ids` strategy and the slug-trimming engine.
- `k8s/naming/tests/qualified.bats` covers the `qualified` strategy, including the naming-budget precedence chain and the pod/CronJob length ceilings.
- `k8s/naming/tests/pattern.bats` covers pattern validation (discriminant, unsafe paths, separator, literal budget) and the `custom` strategy.
- `k8s/naming/tests/discover.bats` covers `np_naming_lookup`, `np_naming_discover_blue`, `np_naming_discover_scope`, and the existing-scope-name freeze behavior.
- `k8s/scope/tests/networking/resolve_service_to_service.bats` covers `names.stable_service` (63-character budget, freeze, custom name); `golden.bats` also diffs the cluster-local URL objects in `goldens/s2s` and `goldens/s2s-custom`.
