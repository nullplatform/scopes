#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export SCRIPT="$PROJECT_ROOT/k8s/deployment/networking/gateway/validate_gateways"
  export SCOPE_VISIBILITY="private"
  export INVALID_ADDITIONAL_GATEWAYS=""
  export KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log"
  export LISTENERS_FIXTURE='["http","in-cluster-80","in-cluster-8080","in-cluster-8081"]'
  export IN_CLUSTER_GATEWAY_FIXTURE="found"
  export STABLE_SERVICE_FIXTURE="absent"

  export CONTEXT='{
    "k8s_namespace": "apps",
    "scope": {"id": 123},
    "names": {"stable_service": "checkout-api-production"},
    "gateway_name": "gateway-internal",
    "gateways": [{"name": "gateway-internal", "namespace": "gateways"}],
    "service_to_service": {
      "enabled": true, "mode": "shared",
      "gateway_name": "gateway-internal", "gateway_namespace": "gateways",
      "listener_prefix": "in-cluster-",
      "ports": [8080, 8081],
      "hostnames": ["checkout-api-production.apps.svc.cluster.local"]
    }
  }'

  kubectl() {
    echo "$*" >> "$KUBECTL_LOG"
    case "$2 $*" in
      "gateway "*"-o name"*) echo "gateway.gateway.networking.k8s.io/$3" ;;
      "gateway "*"-o json"*)
        case "$IN_CLUSTER_GATEWAY_FIXTURE" in
          found) jq -n --argjson names "$LISTENERS_FIXTURE" '{spec: {listeners: [$names[] | {name: ., port: 80, protocol: "HTTP"}]}}' ;;
          missing) echo "Error from server (NotFound): gateways.gateway.networking.k8s.io \"$3\" not found" >&2; return 1 ;;
          forbidden) echo "Error from server (Forbidden): gateways.gateway.networking.k8s.io \"$3\" is forbidden" >&2; return 1 ;;
        esac ;;
      "service "*)
        case "$STABLE_SERVICE_FIXTURE" in
          absent) echo "Error from server (NotFound): services \"$3\" not found" >&2; return 1 ;;
          ours) echo '{"metadata":{"labels":{"scope_id":"123","nullplatform.io/stable-service":"true"}}}' ;;
          other-scope) echo '{"metadata":{"labels":{"scope_id":"999","nullplatform.io/stable-service":"true"}}}' ;;
          foreign) echo '{"metadata":{"labels":{"app":"legacy"}}}' ;;
          forbidden) echo "Error from server (Forbidden): services \"$3\" is forbidden" >&2; return 1 ;;
        esac ;;
    esac
  }
  export -f kubectl

  for helper in np_scope_step_begin np_scope_step_end np_scope_explain np_scope_input np_scope_output np_scope_consumes np_scope_failure; do
    eval "$helper() { :; }"
    export -f "$helper"
  done
}

mock_tracing() {
  export TRACE_LOG="$BATS_TEST_TMPDIR/trace.log"
  for helper in np_scope_step_begin np_scope_step_end np_scope_explain np_scope_input np_scope_output np_scope_consumes np_scope_failure; do
    eval "$helper() { echo \"$helper \$*\" >> \"\$TRACE_LOG\"; }"
    export -f "$helper"
  done
}

@test "service_to_service: not validated when disabled" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.service_to_service)')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOG")" "get gateway gateway-internal -n gateways -o name"
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: succeeds when the gateway has every listener and the name is free" {
  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
✅ Cluster-local URL ready: checkout-api-production.apps.svc.cluster.local through gateways/gateway-internal
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
get gateway gateway-internal -n gateways -o name
get gateway gateway-internal -n gateways -o json
get service checkout-api-production -n apps -o json
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
}

@test "service_to_service: succeeds when the stable Service already belongs to this scope" {
  export STABLE_SERVICE_FIXTURE="ours"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
✅ Cluster-local URL ready: checkout-api-production.apps.svc.cluster.local through gateways/gateway-internal
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: fails naming every missing listener" {
  export LISTENERS_FIXTURE='["http","in-cluster-80"]'

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Gateway 'gateways/gateway-internal' has no listener for the scope's HTTP/gRPC ports: in-cluster-8080 in-cluster-8081
💡 Possible causes:
   - Clients call the cluster-local URL on the ports the application serves, and the gateway only listens on its configured in-cluster ports
🔧 How to fix:
   - Add the ports to gateway.inCluster.ports (base chart) or gateway_in_cluster_ports (base tofu module)
   - Or serve on a port the gateway already listens on: kubectl get gateway gateway-internal -n gateways -o jsonpath='{.spec.listeners[*].name}'
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
get gateway gateway-internal -n gateways -o name
get gateway gateway-internal -n gateways -o json
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
}

@test "service_to_service: honours a custom listener prefix" {
  export LISTENERS_FIXTURE='["s2s-8080","s2s-8081"]'
  export CONTEXT=$(echo "$CONTEXT" | jq '.service_to_service.listener_prefix = "s2s-"')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
✅ Cluster-local URL ready: checkout-api-production.apps.svc.cluster.local through gateways/gateway-internal
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: fails when the in-cluster gateway does not exist" {
  export IN_CLUSTER_GATEWAY_FIXTURE="missing"
  export CONTEXT=$(echo "$CONTEXT" | jq '.service_to_service.mode = "dedicated" | .service_to_service.gateway_name = "gateway-in-cluster"')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ In-cluster gateway 'gateways/gateway-in-cluster' not found
💡 Possible causes:
   - The in-cluster gateway is not installed (gateway.inCluster in the base chart, gateway_in_cluster_enabled in the base tofu module)
   - service_to_service.mode or service_to_service.gateway_name does not match how the cluster was installed
🔧 How to fix:
   - List the gateways in the cluster: kubectl get gateways -n gateways
   - Enable the in-cluster gateway, or fix service_to_service.mode / service_to_service.gateway_name
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: reports an API error on the gateway separately from a missing one" {
  export IN_CLUSTER_GATEWAY_FIXTURE="forbidden"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Could not check gateway 'gateways/gateway-internal': Error from server (Forbidden): gateways.gateway.networking.k8s.io "gateway-internal" is forbidden
💡 Possible causes:
   - The cluster API server is unreachable
   - RBAC denies reading gateways in namespace 'gateways'
🔧 How to fix:
   - Verify cluster connectivity and RBAC: kubectl auth can-i get gateways -n gateways
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: fails when another scope owns the stable name" {
  export STABLE_SERVICE_FIXTURE="other-scope"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Service 'apps/checkout-api-production' already exists and is not this scope's cluster-local URL Service
💡 Possible causes:
   - Another scope renders the same name (same application and scope slugs in this Kubernetes namespace); it belongs to scope_id=999
   - A Service with this name was created outside nullplatform
🔧 How to fix:
   - Set a Cluster-local URL name in the scope's ADVANCED settings, or a gateway.service_to_service.name_pattern unique in namespace 'apps'
   - Or rename or delete the existing Service: kubectl get service checkout-api-production -n apps --show-labels
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: fails when a Service created outside nullplatform has the stable name" {
  export STABLE_SERVICE_FIXTURE="foreign"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Service 'apps/checkout-api-production' already exists and is not this scope's cluster-local URL Service
💡 Possible causes:
   - Another scope renders the same name (same application and scope slugs in this Kubernetes namespace)
   - A Service with this name was created outside nullplatform
🔧 How to fix:
   - Set a Cluster-local URL name in the scope's ADVANCED settings, or a gateway.service_to_service.name_pattern unique in namespace 'apps'
   - Or rename or delete the existing Service: kubectl get service checkout-api-production -n apps --show-labels
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: fails when the stable name cannot be checked" {
  export STABLE_SERVICE_FIXTURE="forbidden"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Could not check service 'apps/checkout-api-production': Error from server (Forbidden): services "checkout-api-production" is forbidden
💡 Possible causes:
   - The cluster API server is unreachable
   - RBAC denies reading services in namespace 'apps'
🔧 How to fix:
   - Verify cluster connectivity and RBAC: kubectl auth can-i get services -n apps
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: traces its own validation step" {
  mock_tracing

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
✅ Cluster-local URL ready: checkout-api-production.apps.svc.cluster.local through gateways/gateway-internal
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
np_scope_step_begin validate-gateways --title Validate gateways for private scope
np_scope_input gateways [{"name":"gateway-internal","namespace":"gateways"}]
np_scope_consumes k8s-gateway:gateways/gateway-internal
np_scope_explain --title Validate gateways for private scope --what All gateways exist: gateways/gateway-internal
np_scope_step_end 0
np_scope_step_begin validate-service-to-service --title Validate cluster-local URL routing
np_scope_input service_to_service {"mode":"shared","gateway":"gateways/gateway-internal","ports":[8080,8081],"hostnames":["checkout-api-production.apps.svc.cluster.local"]}
np_scope_consumes k8s-gateway:gateways/gateway-internal
np_scope_explain --title Validate cluster-local URL routing --what checkout-api-production.apps.svc.cluster.local routes through gateways/gateway-internal
np_scope_step_end 0
EOF
)
  assert_equal "$(cat "$TRACE_LOG")" "$expected"
}

@test "service_to_service: fails the trace step with the missing listeners" {
  mock_tracing
  export LISTENERS_FIXTURE='[]'

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Gateway 'gateways/gateway-internal' has no listener for the scope's HTTP/gRPC ports: in-cluster-8080 in-cluster-8081
💡 Possible causes:
   - Clients call the cluster-local URL on the ports the application serves, and the gateway only listens on its configured in-cluster ports
🔧 How to fix:
   - Add the ports to gateway.inCluster.ports (base chart) or gateway_in_cluster_ports (base tofu module)
   - Or serve on a port the gateway already listens on: kubectl get gateway gateway-internal -n gateways -o jsonpath='{.spec.listeners[*].name}'
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
np_scope_step_begin validate-gateways --title Validate gateways for private scope
np_scope_input gateways [{"name":"gateway-internal","namespace":"gateways"}]
np_scope_consumes k8s-gateway:gateways/gateway-internal
np_scope_explain --title Validate gateways for private scope --what All gateways exist: gateways/gateway-internal
np_scope_step_end 0
np_scope_step_begin validate-service-to-service --title Validate cluster-local URL routing
np_scope_input service_to_service {"mode":"shared","gateway":"gateways/gateway-internal","ports":[8080,8081],"hostnames":["checkout-api-production.apps.svc.cluster.local"]}
np_scope_consumes k8s-gateway:gateways/gateway-internal
np_scope_output missing_listeners ["in-cluster-8080","in-cluster-8081"]
np_scope_failure ListenerNotFound
np_scope_step_end 1 Gateway gateways/gateway-internal has no listener: in-cluster-8080 in-cluster-8081
EOF
)
  assert_equal "$(cat "$TRACE_LOG")" "$expected"
}

@test "service_to_service: fails the trace step on a name collision" {
  mock_tracing
  export STABLE_SERVICE_FIXTURE="other-scope"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Service 'apps/checkout-api-production' already exists and is not this scope's cluster-local URL Service
💡 Possible causes:
   - Another scope renders the same name (same application and scope slugs in this Kubernetes namespace); it belongs to scope_id=999
   - A Service with this name was created outside nullplatform
🔧 How to fix:
   - Set a Cluster-local URL name in the scope's ADVANCED settings, or a gateway.service_to_service.name_pattern unique in namespace 'apps'
   - Or rename or delete the existing Service: kubectl get service checkout-api-production -n apps --show-labels
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
np_scope_step_begin validate-gateways --title Validate gateways for private scope
np_scope_input gateways [{"name":"gateway-internal","namespace":"gateways"}]
np_scope_consumes k8s-gateway:gateways/gateway-internal
np_scope_explain --title Validate gateways for private scope --what All gateways exist: gateways/gateway-internal
np_scope_step_end 0
np_scope_step_begin validate-service-to-service --title Validate cluster-local URL routing
np_scope_input service_to_service {"mode":"shared","gateway":"gateways/gateway-internal","ports":[8080,8081],"hostnames":["checkout-api-production.apps.svc.cluster.local"]}
np_scope_consumes k8s-gateway:gateways/gateway-internal
np_scope_failure StableServiceNameTaken
np_scope_step_end 1 Service apps/checkout-api-production already exists
EOF
)
  assert_equal "$(cat "$TRACE_LOG")" "$expected"
}

@test "service_to_service: a custom Cluster-local URL name taken by a Service outside nullplatform fails with a hint to pick another" {
  export STABLE_SERVICE_FIXTURE="foreign"
  export CONTEXT=$(echo "$CONTEXT" | jq '.scope.capabilities.service_to_service_name = "checkout" | .names.stable_service = "checkout" | .service_to_service.hostnames = ["checkout.apps.svc.cluster.local"]')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout.apps.svc.cluster.local...
❌ Service 'apps/checkout' already exists and is not this scope's cluster-local URL Service
💡 Possible causes:
   - The scope's Cluster-local URL name 'checkout' is already taken in this Kubernetes namespace
   - A Service with this name was created outside nullplatform
🔧 How to fix:
   - Choose another Cluster-local URL name in the scope's ADVANCED settings, or clear it to use the default
   - Or rename or delete the existing Service: kubectl get service checkout -n apps --show-labels
EOF
)
  assert_equal "$output" "$expected"
}
