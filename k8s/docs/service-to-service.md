# Cluster-local URLs

A k8s scope on the Istio HTTPRoute templates can get a cluster-local URL that other apps in the cluster call on the ports the application serves (HTTP, WebSocket and gRPC):

```
http://{app}-{scope}.{k8s namespace}.svc.cluster.local:{main_http_port}
```

`{app}-{scope}.{k8s namespace}.svc`, `{app}-{scope}.{k8s namespace}` and `{app}-{scope}` work too with `nullplatform-base` 2.48.0 or later; with 2.47.x only the full name.

Calls go through the scope's private Istio gateway and follow the same blue-green weights as the scope's public or private route. No sidecars, VirtualServices or DestinationRules. Off by default; with it off the scope renders exactly what it did before.

## How it works

| Object | Name | What it does |
|---|---|---|
| `Service` (`type: ExternalName`) | `names.stable_service` | Resolves to the private gateway's Service, `<private gateway>-istio.<gateway namespace>.svc.cluster.local` |
| `HTTPRoute`, one per HTTP or GRPC port | `<stable service>-http-<port>`, `<stable service>-grpc-<port>` | Attached to listener `in-cluster-<port>` of the gateway; same backends and weights as the scope's route |

- Ports: `main_http_port` plus every `additional_ports` entry of type `HTTP` or `GRPC`. WebSocket (`protocol: web_sockets`) upgrades on the main port pass through the HTTP route.
- GRPC ports use an `HTTPRoute` too (gRPC is HTTP/2; no method matching is needed, and cleanup and verification stay on one kind). Their per-deployment Service port gets `name: grpc-<port>` and `appProtocol: grpc` so the gateway speaks HTTP/2 to the pods, and the stable Service names the port `grpc-<port>`.
- ExternalName does not remap ports: the gateway needs a listener for every port of the scope. The deployment fails naming the missing ones.
- The objects carry `nullplatform.io/stable-service: "true"` and the scope labels, but no `deployment_id`, so they live as long as the scope's route: created by the initial deployment, updated by switch traffic, finalize and rollback, deleted with it.
- The internal routes set `x-nullplatform-source: internal` and the scope's main route removes it, so the logs controller labels the request `traffic=internal` and callers outside the cluster cannot fake it.
- Each object has its own template: `SERVICE_TO_SERVICE_SERVICE_PATH` (the Service), `INITIAL_SERVICE_TO_SERVICE_PATH` and `BLUE_GREEN_SERVICE_TO_SERVICE_PATH` (the internal routes), sharing the labels in `SERVICE_TO_SERVICE_METADATA_PATH`. `route_traffic` appends them to the scope's Istio routes, so they are applied and verified together; `service_to_service_routes` lists the internal routes for validate, verify and cleanup.
- The internal routes end in `-http-<port>` so the naming engine never mistakes them for the scope's main HTTPRoute.

## Gateway

The scope's private gateway, the one its private ingress uses, also for public scopes. The base chart always adds HTTP listeners `in-cluster-<port>` to it, one per port in `gateway.inCluster.ports` (tofu `gateway_in_cluster_ports`, default `[8080]`). They take any host; only the agent may attach routes to them (`gateway.inCluster.routeAttachment`, Deny by default).

- Hostnames: the scope decides them: `<svc>.<ns>.svc.cluster.local`, `<svc>.<ns>.svc`, `<svc>.<ns>` and `<svc>`. `<svc>.<ns>*` are unique because the Service is. The gateway cannot tell the caller's namespace, so the deployment fails if another namespace's route already uses the bare `<svc>` (a rollback leaves it out and warns).
- The scope's main route attaches to the `https` listener (or `http` without TLS) of a gateway that has in-cluster listeners, so its domain never answers on the in-cluster ports.
- In-cluster calls share the Envoy pods of the private ingress.
- With `gateway.useClusterIP: false` the gateway's Service is a LoadBalancer, so the `in-cluster-<port>` ports are also open on the internal load balancer.

## Configuration

Only `gateway.service_to_service_enabled` in the container-orchestration provider (`"true"`/`"false"` or a JSON boolean, default `false`); env vars and scope-configurations are ignored. The providers-api must declare `gateway.service_to_service` in the container-orchestration specification (CLIEN-1247) or it drops the key.

The name is `{app}-{scope}`, trimmed to 63 characters with no id appended; once created, it is kept even if the slugs change. The scope form's **ADVANCED → Cluster-local URL name** (`service_to_service_name`) overrides it; changing it renames the objects (the old ones go at finalize) and the deploy fails if another Service has that name.

## Failures

| Condition | Result |
|---|---|
| Private gateway missing, or no `in-cluster-<port>` listener for a port | Deployment fails before applying, listing what is missing |
| `in-cluster-<port>` listener with a hostname (chart before 2.48.0) | That port's route keeps only the full name |
| Another namespace already uses the bare `<svc>`, or that can't be checked | Deployment fails asking for another Cluster-local URL name |
| A Service with the URL's name exists and is not this scope's | Deployment fails naming the owning scope; nothing is overwritten |
| Any of the above during a rollback | Only warns: the public route is restored; the cluster-local URL, or the route of the affected port (also when the previous deployment has no Service for it), is left out |
| Disabled after being enabled, or a port removed | The objects no longer rendered keep serving the blue deployment during a blue-green and are deleted at finalize or rollback, after the new routes reconcile (on an initial deployment, after its own) |
| Deployment deleted | Its objects are deleted, whether the feature is on or off |
| Finalize while a route of the scope (main or internal) still sends traffic to the previous deployment | Finalize fails before deleting it, naming the routes |
| GRPC port of a deployment created before the feature was on with the default service template (its Service has no `appProtocol: grpc`) | gRPC calls to that deployment fail with `protocol error` until a newer deployment replaces it. The istio service template always sets it |
| Feature turned on while the blue deployment has no per-port Services (created with the istio service template before this release) | That blue-green sends the additional ports 100% to green; the main port follows the switch |

The agent needs `get` on `gateways` in the gateway namespace, `get`/`list`/`delete` on `services` and `httproutes` in the scope's namespace, and `list` on `httproutes` in all namespaces for the bare-name check.

## Downgrading

A scope version without this feature neither updates nor deletes the objects: after its finalize the internal routes point at deleted Services (500), and a delete leaves them behind. Before downgrading, set `enabled` to `"false"` and redeploy every scope that had it on. Objects already left behind:

```sh
kubectl delete svc,httproute -n <namespace> -l nullplatform.io/stable-service=true,scope_id=<scope id>
```

## Limits

- Route ownership: the `base` chart (`gateway.inCluster.routeOwnership`, on by default, Kubernetes >= 1.30) rejects routes on the private gateway that claim a `.svc` name of another namespace. With it off, any namespace allowed to create routes can take a scope's traffic.
- No access control between apps: any pod in the cluster can call any scope's cluster-local URL, as with a plain k8s Service. Restricting callers (e.g. an Istio `AuthorizationPolicy` on the gateway) is out of scope for this version.
