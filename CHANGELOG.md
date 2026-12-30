# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]
- Fix: a private k8s scope on Azure takes the private zone of the cloud provider (`networking.private_dns_zone_name`) as its domain instead of falling back to the public one; `networking.private_domain_name` still wins when set
- Fix: scope workflow traces no longer lose their sub-steps (403) with an account-level agent API key; events carry the deployment's or scope's NRN

## [1.25.1] - 2026-12-28
- Fix: rolling back the first deployment of a k8s scope no longer fails after deleting it when an override step left `set -e` on
- Fix: a k8s deployment that creates the scope's IAM role deletes it when a policy cannot be attached
- Fix: the error for an invalid `IAM` value says how to fix it

## [1.25.0] - 2026-12-23
- k8s scopes run as a Kubernetes service account of their own when `IAM.ENABLED` is off: `<IAM.PREFIX>-<scope id>`, the name IAM gives it, or `nullplatform-scope-<scope id>` without a prefix, with no IAM role and no annotation. The scope's create builds it and its delete removes it. A scope created before gets it on its next deployment, and its pods move to it from the namespace's `default` service account. The agent needs to create, patch and delete `serviceaccounts` in the scopes' namespaces. With `IAM.ENABLED` on nothing changes
- k8s scopes created before `IAM.ENABLED` was turned on get their IAM role and service account on their next deployment, and a failed role lookup says whether the agent lacks `iam:GetRole` or AWS could not be reached
- k8s scopes with `IAM.MODE: pod_identity` recreate a missing pod identity association on their next deployment. The agent needs `eks:ListPodIdentityAssociations`

## [1.24.0] - 2026-12-22
- k8s scopes also read `traffic_proxy` (`nginx` or `istio`) from `traffic_manager.traffic_proxy` in the container-orchestration provider. `scope-configurations` takes precedence over it, and it takes precedence over the `TRAFFIC_PROXY` environment variable. Nothing changes while it is not set
- Fix: a k8s deployment fails at once and names the cause when an ALB subnet runs out of IP addresses or an invalid ingress blocks its ALB group
- k8s scope metrics pick their source from the organization's metrics provider: a Datadog provider (`credentials.api_key`) queries Datadog, a Prometheus one (`server.url`) queries Prometheus, from the same `scopes/containers` image. The `containers-datadog` image is no longer published: an agent that ran it pins `scopes/containers` with no `NP_OVERRIDES_PATH`. `datadog/` stays as a deprecated compatibility overlay that forces the Datadog source, so legacy channels passing `--overrides-path=.../datadog` keep working unchanged
- k8s scopes with `IAM.MODE: gke` or `azure` can run each scope under a Kubernetes service account of its own with `IAM.IDENTITY: scope`: `np-scope-<scope id>`, deleted with the scope; in `azure`, with a managed identity of its own of the same name, tagged with its `scope_id`, whose `principal_id`, `client_id` and `resource_id` the scope also publishes in `scope_identity`. The scope publishes it in its service's `scope_identity` attribute, so the services it links to can grant it access. The default, `IAM.IDENTITY: application`, keeps the shared `np-<application id>-<environment>`. Whatever `IAM.IDENTITY` is, a scope in `gke` or `azure` mode publishes in `scope_identity` the service account (and in `azure` the managed identity) it runs as, so services take the identity from the scope instead of deriving its name
- k8s scopes can give the applications an Azure identity on AKS with `IAM.MODE: azure`. The scopes of an application in an environment share the `gke` service account `np-<application id>-<environment>`, and each one gets a user-assigned managed identity of the same name in `IAM.AZURE.RESOURCE_GROUP` of `IAM.AZURE.SUBSCRIPTION_ID`, trusted through a federated credential of the cluster's OIDC issuer. The service account is annotated with the identity's client id and the pods are labelled `azure.workload.identity/use`, so the Azure SDKs sign in as it with no configuration, and services can grant Azure roles to the identity. Deleting the last scope of the application in the environment deletes the identity once no other cluster's credential is left. The agent needs `Managed Identity Contributor` on the resource group

## [1.23.1] - 2026-12-21
- The containers and scheduled-task images run on worker-bridge 2.0.10 with sqlite-libs 3.54.1-r1, and kube-logger and kubectl 1.37.4 built with Go 1.26.12 and golang.org/x/net 0.64.0

## [1.23.0] - 2026-12-15
- Fix: deleting a k8s scope removes its Route53 record when it points to another load balancer, such as one replaced when the cluster was recreated. The delete used to fail reporting missing Route53 permissions. Route53 errors now show the AWS message
- k8s scopes can run under a Kubernetes service account for GKE Workload Identity with `IAM.MODE: gke`: no AWS calls, no IAM role and no EKS annotation. The service account is shared by the scopes of an application in an environment and named `np-<application id>-<environment>`, where the environment is the lowercased value of the scope dimension in `IAM.DIMENSION` (default `environment`, which must match the service's `identity_dimension`). A value that is not a DNS-1123 label, or a name over 63 characters, fails. A service can grant GCP roles to the service account's Workload Identity principal when it is linked, before the scope exists. Deleting the last scope of the application with that dimension value deletes the service account; if the scopes cannot be listed, or a listed scope has no dimensions, it is kept with a warning. A deployment creates the service account when it is missing and fails if it cannot apply it; deleting or rolling back a deployment never deletes it. `k8s_modifiers` labels named `application_id` or `environment` are left out of it
- Fix: the scheduled-task image ships yq, like the containers image. Override steps that call it failed with `yq: command not found`
- Fix: a k8s scope creation with ALB autocreate on provisions a new ALB when the provider lists an ALB that does not exist in AWS.
- Fix: ALB autocreate runs only on k8s scope creation. Scope deletion and deployments could register an ALB name in the provider that nothing created

## [1.22.6] - 2026-12-10
- Fix: k8s and scheduled task scope logs pass their arguments to kube-logger as given, without a second round of shell parsing. A filter containing `$` or `"` used to reach it altered
- Fix: restart, pause/resume autoscaling, set instances, kill instance and diagnose of a k8s scope fall back to the namespace the deployment is configured with, the scope-configurations provider and `NAMESPACE_OVERRIDE` included, when the scope's objects cannot be found or listed. They used to fall back to the container-orchestration provider or `K8S_NAMESPACE` only. Diagnose also looks the scope up by its id when the context does not carry it
- Fix: a k8s scope placed in a namespace one configuration source names keeps being found there when another source names a different namespace, for deployments and day-2 actions alike. Only the namespace of the source that takes precedence used to count, so a scope in a namespace without the `nullplatform=true` label failed with `NamespaceNotManaged`
- k8s and scheduled task scopes can refuse log and metric reads for a scope this cluster does not run (`TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true`, off by default), so organizations with several clusters get the answer of the cluster that runs it

## [1.22.5] - 2026-12-09
- Fix: run-once scheduled task scopes with the `qualified` or `custom` naming strategy start their Job and report its result. The Job referenced its Secrets by the `ids` names, so its pod never started (`CreateContainerConfigError`), and the deploy waited for a Job of that name until it timed out

## [1.22.4] - 2026-12-09
- Security patch: the containers and scheduled-task images run kubectl 1.37.4 and sqlite-libs 3.54.1, which clears their remaining known vulnerabilities

## [1.22.3] - 2026-12-04
- Security patch: the containers image no longer bundles OpenTofu and helm, which the scopes do not run, removing the vulnerabilities they carried

## [1.22.2] - 2026-12-04
- Security patch: the scope images run on worker-bridge 2.0.9 (np 2.13.1) with OpenTofu 1.13.11, kubectl 1.37.3, helm 3.22.1 and a rebuilt kube-logger, which clears known vulnerabilities in the images

## [1.22.1] - 2026-12-03
- k8s scopes with Route53 DNS keep the ALB of their existing ingress when they have no Route53 record
- k8s scopes can stop reusing the ALB of their Route53 record with `ALB_ROUTE53_LOOKUP_ENABLED: false`
- k8s scopes can create their IAM role under another IAM path with `IAM.PATH` (default `/nullplatform/custom-scopes/`)

## [1.22.0] - 2026-11-27
- k8s scopes can limit the visibility options of the create form with `VISIBILITY_OPTIONS` (default `public,internal`). With a single option, e.g. `template_env_vars = { VISIBILITY_OPTIONS = "internal" }` in `scope_definition`, the form hides the Visibility selector and new scopes get that option; the spec keeps accepting both values, so existing scopes stay valid. The render fails on an unknown value or on a `DEFAULT_VISIBILITY` it does not offer
- k8s scopes can rename the visibility options of the create form with `VISIBILITY_PUBLIC_LABEL` (default "Internet") and `VISIBILITY_INTERNAL_LABEL` (default "Private"), e.g. `template_env_vars = { VISIBILITY_INTERNAL_LABEL = "Internal" }` in `scope_definition`. Only the text changes; scopes are still stored as `public` or `internal`

## [1.21.0] - 2026-11-24
- k8s scopes with `traffic_proxy: istio` deploy without the nginx traffic sidecar and take HTTP metrics from the Istio gateway (not available on ARO clusters).
- Fix: k8s scopes with the WebSocket protocol run the configured traffic manager version (`traffic_manager.version`, `latest` by default) instead of the frozen `websocket2` build, which misses nginx security fixes. A version pinned below 1.8.0, the first one that proxies WebSocket connections, keeps `websocket2` and logs a warning
- k8s deployments now warn when the traffic manager sidecar runs on the `latest` tag because no version is configured. `latest` stays the default; set `traffic_manager.version` in the container-orchestration provider to pin it
- k8s scopes can give their pods an IAM role through EKS Pod Identity instead of IRSA with `IAM.MODE: pod_identity`
- k8s scopes accept a pattern such as `{.account.slug}-{.namespace.slug}` in `IAM.PREFIX` and additional role tags in `IAM.TAGS`, rendered by the resource naming engine
- k8s, azure, azure-aro and onprem scopes default to `internal` visibility (was `public`); set `template_env_vars = { DEFAULT_VISIBILITY = "public" }` in `scope_definition` to keep `public`
- k8s, azure, azure-aro and onprem scopes label the `internal` visibility option "Private" instead of "Main Account". The stored value is still `internal`
- Fix: k8s and scheduled task scopes no longer follow the `scope_id` label into any namespace. The scope's objects count only in a trusted namespace: the configured fixed one, the default `nullplatform`, or one labeled `nullplatform=true`
- k8s and scheduled task actions fail when a scope's objects are in more than one trusted namespace, or only in untrusted ones; objects in an untrusted namespace are ignored when a trusted one has the scope's objects
- Scopes running in a namespace created by hand, after changing `cluster.namespace` (`default` included) or reused by a pattern in 1.20.0, fail until it is labeled: `kubectl label namespace <name> nullplatform=true`
- Fix: with a namespace pattern, a k8s or scheduled task action fails when the agent cannot list the scope's objects, instead of deploying the scope again in a newly rendered namespace
- Fix: a namespace pattern (`cluster.namespace: "{.namespace.slug}"`) no longer renders `default`, `kube-*`, a gateway namespace (additional gateways included) or, when the agent runs in the cluster, the agent's namespace. It reuses an existing namespace only if it carries `nullplatform=true`, and does not adopt one created by someone else while the scope creates it
- k8s diagnose runs even when the scope's namespace is refused, in the namespace of the scope's pods
- k8s scopes log a warning when no `networking.domain_name` (or `networking.private_domain_name` for private scopes) is configured in scope-configurations or cloud-providers and they fall back to the default `nullapps.io` domain
- Fix: the on-premise containers scope spec is up to date with the k8s one again. It had stopped following it in May: scopes created from it now get `main_http_port`, the `HTTP` type (and default) of `additional_ports`, and `cpu_millicores_limit` / `ram_memory_limit`, with the form labels that came with them. Existing on-premise scopes stay valid: the three fields have defaults

## [1.20.0] - 2026-11-04
- k8s and scheduled task scopes can run each nullplatform namespace in its own Kubernetes namespace: `cluster.namespace` (or `K8S_NAMESPACE`) accepts a pattern rendered by the resource naming engine, e.g. `{.namespace.slug}`, `{.account.slug}-{.namespace.slug}` or `{.namespace.slug}-{.scope.dimensions.environment}`. The namespace is created on first use. It reads the setting from the provider, so it works with orchestrated workers, where `NAMESPACE_OVERRIDE` from the channel does not arrive
- Fix: k8s and scheduled task scopes and their deployments are kept in the namespace they were deployed to, even if the configured namespace changes
- Fix: logs, instances, restart, pause/resume autoscaling, set instances, kill instance and diagnose of a k8s scope, and trigger, wait job, kill instance and logs of a scheduled task, now look for its pods in the namespace where the scope runs. Logs and instances always looked in `NAMESPACE_OVERRIDE` or `nullplatform`, and scheduled task logs in `nullplatform`
- Fix: a k8s deployment now applies its manifests in dependency order (secrets, service, deployment, scaling, PDB, ingress last) and deletes them in reverse. The ingress was applied before the service it routes to existed, and the AWS Load Balancer Controller then failed the model of the whole ingress group (every scope on that ALB) for about a minute on every deploy

## [1.19.0] - 2026-10-29
- k8s scopes can wait in preStop with the kubelet sleep action instead of `/bin/sleep` (`PRESTOP_SLEEP_MODE=native` or `deployment.prestop_sleep_mode` in scope-configurations, Kubernetes 1.30+ on every node), so images without a shell (distroless, scratch) no longer stop at once and return 502s during pod replacements. The default stays `exec`
- Fix: searching the logs of a k8s scope over a wide time range now finds matches past the first read of each pod, instead of returning "No logs" with an empty token that ended pagination
- k8s deployment actions on the same scope now run one at a time: an action launched while another is running waits for it instead of overlapping
- Fix: a k8s deployment action that arrives again after its deployment already moved past it (e.g. a late finalize) now ends successfully instead of failing
- k8s scopes on Istio can publish their route on additional gateways with `additional_public_gateways` / `additional_private_gateways`
- k8s scopes on Istio honor the gateway namespace set in `gateway_namespace` or in the container-orchestration provider, instead of always using `gateways`
- Fix: a k8s deployment on Istio now fails when a configured gateway does not exist or rejects the route, instead of reporting success
- The trace of initial, blue/green and traffic-switch k8s deployments shows a "Configure ingress" step; on Istio it shows each gateway the route is published on, with its validation and reconciliation status
- Fix: the Pod Disruption Budget of a k8s scope now selects the deployment's pods. Its selector used an `app` label the pods never carry, so it protected nothing during node drains
- Fix: a k8s scope's Pod Disruption Budget lets pods that are not ready be evicted, so a scope stuck in a crash loop never blocks a node drain
- k8s scopes on AKS can make their Azure DNS calls as a managed identity chosen per dimension (AKS Workload Identity), configured through the Identity & Access provider or the `CONTAINERS_AZURE_CLIENT_ID` / `CONTAINERS_AZURE_CLIENT_ID_DEFAULT` env vars, instead of the agent's Service Principal client secret
- Fix: the assume role step now runs only on EKS; on AKS/ARO it no longer tries `sts:AssumeRole` (which failed every workflow when the account also had an AWS IAM provider)
- Fix: deleting a k8s scope on Azure DNS now fails with a hint when the DNS record cannot be deleted, instead of reporting success
- Fix: deleting a k8s deployment now also removes the finalizers from the ingresses of its additional HTTP and GRPC ports
- Fix: a `kubectl delete` in a k8s workflow now gives up after `KUBECTL_DELETE_TIMEOUT_SECONDS` (default 300) instead of waiting forever on a stuck finalizer
- Fix: a k8s scope with a TCP health check now becomes ready on Alpine-based traffic manager images (1.8.1, v1.9.0). The sidecar probe checked `localhost`, which resolves to IPv6 there while nginx listens only on IPv4, so the pod never became ready and the deployment failed after 10 minutes
- The trace of a failed k8s or scheduled task run labels its failure cause (`failure.reason`, plus the probe and its mode for health checks), so runs can be queried by cause, and a failed scheduled task Job reports how its container ended (e.g. OOMKilled, exit 137) instead of only `BackoffLimitExceeded`

## [1.18.0] - 2026-09-29
- Fix: the Instances tab of a k8s scope now reports the application container's CPU, memory and architecture, instead of the traffic sidecar's
- Fix: diagnose on a k8s scope now attaches the application's logs to a pod stuck in not-ready, instead of the traffic sidecar's
- Fix: k8s rollbacks now show why the rolled-back deployment failed (image pull error, crash loop, OOM, failed health check), instead of always printing the generic "Application Startup Issue Detected" hints
- Fix: k8s scopes on Route53 keep the ALB their DNS record points to on every deployment, instead of silently falling back to least-loaded selection and moving the ingress to another ALB (which can leave the scope without traffic). The record is now looked up in both hosted zones, the one matching the scope visibility first, and aliases with the `dualstack.` prefix (as created from the AWS console) are matched
- k8s scopes can name Kubernetes objects `checkout-api-production-789012` instead of `d-123456-789012`
- k8s scopes can define their own object naming pattern with `naming.strategy: custom` and `naming.deployment_pattern`
- A `custom` naming pattern missing its uniqueness id now gets it appended automatically instead of failing the deploy
- Fix: manually triggering a scheduled task now reports an unreachable cluster or RBAC denial separately from a missing CronJob
- Add a "Run once" option to scheduled task scopes: the task runs a single time when the scope is deployed instead of on a recurring schedule, and the deployment waits for it to finish

## [1.17.0] - 2026-09-11
- Fix: turning off the health check on a k8s, azure or azure-aro scope now removes the liveness, readiness and startup probes from every container of the pod
- Fix: k8s scopes that have both a custom domain and additional ports now deploy, instead of failing with "Failed to build ingress template"

## [1.16.3] - 2026-09-08
- Add: remove resource level restriction for `elasticloadbalancing:Describe*` permissions as AWS does not support it.
- Fix: k8s deployment logs no longer show a "np_trace_flush: command not found" error when tracing is disabled

## [1.16.2] - 2026-09-08
- Fix: the scheduled-task worker image now runs the k8s scope with the scheduled_task overlay (`NP_OVERRIDES_PATH`), like the legacy channel does — it previously executed the overlay's partial workflows as the whole scope — and ships aws-cli, which the k8s scripts need from the assume_role step onwards
- The publish pipeline now registers every scope image artifact with its release tag, so packages can resolve a worker image by tag (`lookup = true` + `meta.tag`) instead of copying digests around
- Publish pipeline fixes: image names corrected to the existing ECR repositories (scopes/scheduled-task, scopes/containers-datadog — v1.16.1's images were recovered via backfill), a `workflow_dispatch` recovery path that publishes an existing tag building the tag's own commit, and the GitHub release upsert no longer fails when the job has no checkout

## [1.16.1] - 2026-09-02
- Fix: the Instances tab of the performance view now shows every pod of a k8s scope. The instance list had a hard cap of 10 that nothing could override, so a scope with 20 pods showed only the first 10 and the table had no next page. A `limit` in the request is honored, the `LIMIT` env var on the agent stays as the operator override, and with neither every pod is returned

## [1.16.0] - 2026-09-02
- k8s scopes now show live, step-by-step progress in the dashboard when a scope is created, updated or deleted, and for every deployment action (deploy, switch traffic, finalize, rollback, delete, diagnose, kill instance, restart pods, pause/resume autoscaling, set instance count): each step with its duration, and long waits (load balancer, DNS, instance health) saying what they are waiting for. Requires `NP_API_KEY` on the agent; without it everything works as before
- Failed k8s deployments now explain why on the step that failed, and what to do about it: image pull errors with the registry's message, out-of-memory kills, crash exit codes with the application's last log lines, and failing health checks with the path and response detected
- k8s **diagnose** now shows what each check found (summary, severity, affected pods, recommended action) instead of a list of green steps
- k8s scopes can now pin the traffic-manager sidecar version cluster-wide via the container-orchestration provider's `traffic_manager.version`, instead of only per-scope
- Publish containers and scheduled task scopes as docker images
- Remove unused cloudwatch annotations from deployment objects
- Fix: log queries on k8s scopes now return the time range that was selected, instead of the most recent lines whatever range was chosen
- Fix: paging through logs on k8s scopes no longer repeats lines already shown, and now reaches the end of the selected range
- Fix: diagnose on k8s scopes no longer fails to publish its results when a check collects application logs

## [1.15.1] - 2026-08-12
- Fix: gRPC additional ports on k8s scopes now leave the declared port free for the application, so a gRPC server can bind the port configured in the scope instead of failing to start with "address already in use". gRPC ports now work the same way HTTP ones already did
- k8s scopes now reject an additional port above 55535 at deploy time, with a message explaining the limit, instead of starting a deployment whose traffic sidecar could never come up
- k8s scopes with gRPC additional ports now require traffic-manager image `1.7.0` or newer; on older images the gRPC sidecar never starts and the deployment stays unhealthy

## [1.15.0] - 2026-08-10
- Fix: **finalize** and **rollback** on blue/green k8s scopes now wait until the load balancer sends all traffic to the surviving deployment before deleting the other one, preventing the 5xx window that happened when it was deleted mid-switch (these actions may take slightly longer as a result)
- k8s scope: the main traffic-manager sidecar's listener port is now configurable via `main_traffic_manager_port` (default `80`), for clusters that do not allow pod-to-pod traffic on port 80

## [1.14.0] - 2026-08-03
- k8s scope deployments now report launched and healthy instance counts, so the deployment page shows live "X/Y launched" and "X/Y healthy" progress
- Fix: triggering a scheduled task job on a scope that is not deployed now fails with a clear "deploy the scope first" message instead of an opaque error
- Add "Kill instance" action to scheduled task scopes to terminate an individual running job instance

## [1.13.0] - 2026-07-10
- Add support to get AWS credentials via assume role
- Add support to auto-create ALBs on scope create
- Fix race condition on IAM role creation when multiple scopes are created concurrently
- Add nodeSelector support for scheduled task scopes

## [1.12.0] - 2026-06-08
- Fix: do not inject file parameter as env vars
- Public and private scopes now register DNS records in their correct Route53 hosted zone when using `DNS_TYPE=external_dns`, preventing cross-zone record leakage
- Add configurable main HTTP port for k8s scopes (default 8080) and HTTP support for additional ports
- Improve **wait deployment active** failure logging: consolidate repeated `Unhealthy` probe events per pod into a single human-readable line, emit a progress heartbeat every 10% of timeout, and surface a targeted suggested fix based on the probe failure mode (port not open / HTTP non-2xx / probe timeout)
- Add configurable memory and CPU limits, independent from requests, for k8s scope containers
- Improve **k8s/diagnose** evidence: every check now emits structured evidence following a documented schema (`summary`, `severity`, `affected`, `details`, `suggested_actions`), failure findings embed the relevant pod log slice (current or previous depending on the failure mode), and a new **Application Logs** category surfaces the user-owned `application` container's log tail directly in the UI

## [1.11.0] - 2026-04-16
- Add unit testing support
- Add scope configuration
- Improve **k8s/backup** logging format with detailed error messages and fix suggestions
- Add unit tests for **k8s/backup** module (backup_templates and s3 operations)
- Add ALB capacity validation on scope creation. Requires additional AWS permissions: `elasticloadbalancing:DescribeLoadBalancers`, `elasticloadbalancing:DescribeListeners`, `elasticloadbalancing:DescribeRules`
- Add ALB target group capacity validation on deployment. Requires additional AWS permission: `elasticloadbalancing:DescribeTargetGroups`
- Add support for multiple ALBs
- Add configurable memory and cpu limit for traffic manager
- Add ALB metrics publishing to CloudWatch or Datadog (rule count and target group count per ALB)
- Fix blue-green switch-traffic failure when `additional_ports` (e.g., gRPC) are added to a scope after the initial deployment

## [1.10.1] - 2026-02-13
- Hotfix on wait_deployment_iteration

## [1.10.0] - 2026-01-14
- Add support to configure the traffic manager nginx through a configmap.
- Add **k8s/diagnose** documentation && new checks
- Fix **k8s/diagnose** checks, adding logs && improvements
- Add support for `NAMESPACE_OVERRIDE` configuration in k8s scope and deployment actions.
- Change delete cluster objects to maintain only one deployment_id per scope
- Do not execute actions that are not valid for current deployment status
- Upgrade libs versions in k8s/log/kube-logger-go

## [1.9.0] - 2025-12-17
- Add namespace validation and auto-creation
- Add deployment hints for failed deployments
- Add wait for ingress reconciliation
- Only wait for blue deployment when using rolling deployment strategy
- Add **k8s/diagnose**: New diagnostic workflows and checks for troubleshooting Kubernetes scopes (scope, service, and networking diagnostics)

## [1.8.0] - 2025-11-28
- Add support for multiple override layers
- Add support for IAM / IRSA on Scheduled task

## [1.7.0] - 2025-11-11
- Add support for image pull secret on scheduled task
- Add support for Azure Aro Scopes
- Allow to read custom percentile metrics
- Sanitize volume name patterns (replace _ with -)

## [1.6.0] - 2025-10-22
- Add deployment improvements to scheduled task
- Add support for file parameters

## [1.5.1] - 2025-10-10
- Fix support for public and private domains

## [1.5.0] - 2025-10-09
- Scope deletion process is idempontent (ignore not found errors when deleting resources)
- Add support to configure a Pod Disruption Budget
- Add websocket support
- Add support for public and private domains

## [1.4.0] - 2025-09-26
- Add support for external DNS in networking configuration
- Trim service names to 63 characters at most

## [1.3.0] - 2025-09-19
- Add support to expose additional gRPC ports
- Add support for custom domains

## [1.2.0] - 2025-09-15
- Add support for reading logs from Datadog

## [1.1.0] - 2025-09-04
- Improve logging pagination logic
- Increase logging paging to 20 logs per page
- Fixes on Azure Routes creatoin

## [1.0.0] - 2025-09-04
- Add base implementation for Kubernetes scopes
- Add base implementation for Scheduled Task scopes
- Created base repo structure
