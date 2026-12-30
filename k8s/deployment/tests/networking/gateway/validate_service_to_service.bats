#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export SCRIPT="$PROJECT_ROOT/k8s/deployment/networking/gateway/validate_gateways"
  export INGRESS_FILE="$BATS_TEST_TMPDIR/ingress.yaml"
  : > "$INGRESS_FILE"
  export SCOPE_VISIBILITY="private"
  export INVALID_ADDITIONAL_GATEWAYS=""
  export KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log"
  export LISTENERS_FIXTURE='["http","in-cluster-80","in-cluster-8080","in-cluster-8081"]'
  export IN_CLUSTER_GATEWAY_FIXTURE="found"
  export STABLE_SERVICE_FIXTURE="absent"

  export CONTEXT='{
    "k8s_namespace": "apps",
    "names": {"stable_service": "checkout-api-production"},
    "gateway_name": "gateway-internal",
    "gateways": [{"name": "gateway-internal", "namespace": "gateways"}],
    "main_http_port": 8080,
    "scope": {"id": 123, "capabilities": {"additional_ports": [{"port": 8081, "type": "HTTP"}, {"port": 9000, "type": "TCP"}]}},
    "service_to_service": {
      "enabled": true,
      "gateway_name": "gateway-internal", "gateway_namespace": "gateways",
      "listener_prefix": "in-cluster-",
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
          other-scope) echo '{"metadata":{"labels":{"scope_id":"999","scope":"production","application":"payments","nullplatform.io/stable-service":"true"}}}' ;;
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
get service checkout-api-production -n apps -o json
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
}

@test "service_to_service: fails when the private gateway does not exist" {
  export IN_CLUSTER_GATEWAY_FIXTURE="missing"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout-api-production.apps.svc.cluster.local...
❌ Private gateway 'gateways/gateway-internal' not found
💡 Possible causes:
   - The private gateway name or namespace is misspelled in the scope-configurations or container-orchestration provider
   - The private gateway is not installed (gateway.internal in the base chart)
🔧 How to fix:
   - List the gateways in the cluster: kubectl get gateways -n gateways
   - Fix the private gateway name, or disable gateway.service_to_service_enabled in the container-orchestration provider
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
❌ Cluster-local URL name 'checkout-api-production' is already used by scope 'production' of application 'payments' (scope_id=999)
🔧 How to fix:
   - Set a Cluster-local URL name in this scope's ADVANCED settings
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
❌ Service 'apps/checkout-api-production' already exists and was not created by nullplatform
🔧 How to fix:
   - Set a Cluster-local URL name in this scope's ADVANCED settings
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
np_scope_input service_to_service {"gateway":"gateways/gateway-internal","hostnames":["checkout-api-production.apps.svc.cluster.local"]}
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
np_scope_input service_to_service {"gateway":"gateways/gateway-internal","hostnames":["checkout-api-production.apps.svc.cluster.local"]}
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
❌ Cluster-local URL name 'checkout-api-production' is already used by scope 'production' of application 'payments' (scope_id=999)
🔧 How to fix:
   - Set a Cluster-local URL name in this scope's ADVANCED settings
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
np_scope_input service_to_service {"gateway":"gateways/gateway-internal","hostnames":["checkout-api-production.apps.svc.cluster.local"]}
np_scope_consumes k8s-gateway:gateways/gateway-internal
np_scope_failure StableServiceNameTaken
np_scope_step_end 1 Cluster-local URL name checkout-api-production is already used by scope 'production' of application 'payments' (scope_id=999)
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
❌ Service 'apps/checkout' already exists and was not created by nullplatform
🔧 How to fix:
   - Choose another Cluster-local URL name in this scope's ADVANCED settings, or clear it to use the default
   - Or rename or delete the existing Service: kubectl get service checkout -n apps --show-labels
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: two scopes with the same custom Cluster-local URL name: the second one fails naming the first" {
  export STABLE_SERVICE_FIXTURE="other-scope"
  export CONTEXT=$(echo "$CONTEXT" | jq '.scope.capabilities.service_to_service_name = "checkout" | .names.stable_service = "checkout" | .service_to_service.hostnames = ["checkout.apps.svc.cluster.local"]')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-internal' exists
✅ All gateways exist: gateways/gateway-internal
🔍 Validating cluster-local URL routing for checkout.apps.svc.cluster.local...
❌ Cluster-local URL name 'checkout' is already used by scope 'production' of application 'payments' (scope_id=999)
🔧 How to fix:
   - Choose another Cluster-local URL name in this scope's ADVANCED settings
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: a kubectl warning on stderr does not break reading the gateway" {
  kubectl() {
    echo "Warning: client-side throttling" >&2
    case "$2 $*" in
      "gateway "*"-o name"*) echo "gateway.gateway.networking.k8s.io/$3" ;;
      "gateway "*"-o json"*) jq -n --argjson names "$LISTENERS_FIXTURE" '{spec: {listeners: [$names[] | {name: .}]}}' ;;
      "service "*) echo "Error from server (NotFound): services \"$3\" not found" >&2; return 1 ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT" 2>/dev/null'

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ Cluster-local URL ready: checkout-api-production.apps.svc.cluster.local through gateways/gateway-internal"
}

# Rollback: cluster-local URL problems only warn, so the public route is always restored.
rollback_setup() {
  export SERVICE_TO_SERVICE_WARN_ONLY=true
  export MISSING_BACKENDS=""
  cat > "$INGRESS_FILE" <<'YAML'
kind: HTTPRoute
metadata:
  name: k-8-s-checkout-api-production-123-internal
spec:
  rules:
    - backendRefs:
        - name: d-123-1
---
kind: Service
metadata:
  name: checkout-api-production
  labels:
    nullplatform.io/stable-service: "true"
---
kind: HTTPRoute
metadata:
  name: checkout-api-production-http-8080
  labels:
    nullplatform.io/stable-service: "true"
spec:
  rules:
    - backendRefs:
        - name: d-123-1
---
kind: HTTPRoute
metadata:
  name: checkout-api-production-http-8081
  labels:
    nullplatform.io/stable-service: "true"
spec:
  rules:
    - backendRefs:
        - name: d-123-1-http-8081
YAML
  kubectl() {
    echo "$*" >> "$KUBECTL_LOG"
    case "$1 $2 $*" in
      "get gateway "*"-o name"*) echo "gateway.gateway.networking.k8s.io/$3" ;;
      "get gateway "*"-o json"*)
        [ "$IN_CLUSTER_GATEWAY_FIXTURE" = "missing" ] && { echo "Error from server (NotFound): gateways \"$3\" not found" >&2; return 1; }
        jq -n --argjson names "$LISTENERS_FIXTURE" '{spec: {listeners: [$names[] | {name: .}]}}' ;;
      "get service "*"-o name"*)
        [[ " $MISSING_BACKENDS " == *" $3 "* ]] && { echo "Error from server (NotFound): services \"$3\" not found" >&2; return 1; }
        echo "service/$3" ;;
      "get service "*)
        [ "$STABLE_SERVICE_FIXTURE" = "other-scope" ] && { echo '{"metadata":{"labels":{"scope_id":"999","scope":"production","application":"payments","nullplatform.io/stable-service":"true"}}}'; return 0; }
        echo "Error from server (NotFound): services \"$3\" not found" >&2; return 1 ;;
    esac
  }
  export -f kubectl
}

manifest_names() {
  yq -N '.kind + "/" + .metadata.name' "$INGRESS_FILE"
}

@test "service_to_service: a rollback without the private gateway warns and leaves the cluster-local URL out" {
  rollback_setup
  export IN_CLUSTER_GATEWAY_FIXTURE="missing"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "⚠️  Private gateway 'gateways/gateway-internal' not found; rolling back without restoring the cluster-local URL"
  assert_equal "$(manifest_names)" "HTTPRoute/k-8-s-checkout-api-production-123-internal"
}

@test "service_to_service: a rollback whose name belongs to another scope warns and applies none of its objects" {
  rollback_setup
  export STABLE_SERVICE_FIXTURE="other-scope"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "⚠️  Cluster-local URL name 'checkout-api-production' is already used by scope 'production' of application 'payments' (scope_id=999); rolling back without restoring the cluster-local URL"
  assert_equal "$(manifest_names)" "HTTPRoute/k-8-s-checkout-api-production-123-internal"
  run grep -c '^delete' "$KUBECTL_LOG"
  assert_equal "$output" "0"
}

@test "service_to_service: a rollback leaves out and deletes the route of a port without a listener" {
  rollback_setup
  export LISTENERS_FIXTURE='["in-cluster-8080"]'

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "⚠️  Gateway 'gateways/gateway-internal' has no listener for it; rolling back without the cluster-local route checkout-api-production-http-8081"
  assert_equal "$(manifest_names)" "HTTPRoute/k-8-s-checkout-api-production-123-internal
Service/checkout-api-production
HTTPRoute/checkout-api-production-http-8080"
  assert_equal "$(grep '^delete' "$KUBECTL_LOG")" "delete httproute -n apps --ignore-not-found -l nullplatform.io/stable-service=true,scope_id=123 --field-selector metadata.name=checkout-api-production-http-8081"
}

@test "service_to_service: a rollback leaves out and deletes the route whose previous Service is gone" {
  rollback_setup
  export MISSING_BACKENDS="d-123-1-http-8081"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "⚠️  Service 'apps/d-123-1-http-8081' of the previous deployment not found; rolling back without the cluster-local route checkout-api-production-http-8081"
  assert_equal "$(manifest_names)" "HTTPRoute/k-8-s-checkout-api-production-123-internal
Service/checkout-api-production
HTTPRoute/checkout-api-production-http-8080"
  assert_equal "$(grep '^delete' "$KUBECTL_LOG")" "delete httproute -n apps --ignore-not-found -l nullplatform.io/stable-service=true,scope_id=123 --field-selector metadata.name=checkout-api-production-http-8081"
}

@test "service_to_service: only the rollback workflow only warns" {
  local workflows="$PROJECT_ROOT/k8s/deployment/workflows"
  assert_equal "$(yq '.configuration.SERVICE_TO_SERVICE_WARN_ONLY' "$workflows/rollback.yaml")" "true"
  for wf in initial blue_green switch_traffic finalize delete; do
    assert_equal "$(yq '.configuration.SERVICE_TO_SERVICE_WARN_ONLY' "$workflows/$wf.yaml")" "null" || return 1
  done
}

@test "service_to_service: a listener that only takes *.svc.cluster.local (chart before 2.48.0) keeps only the full name on its route" {
  cat > "$INGRESS_FILE" <<'YAML'
kind: HTTPRoute
metadata:
  name: checkout-api-production-http-8080
  labels:
    nullplatform.io/stable-service: "true"
spec:
  hostnames:
    - checkout-api-production.apps.svc.cluster.local
    - checkout-api-production.apps.svc
    - checkout-api-production.apps
    - checkout-api-production
---
kind: HTTPRoute
metadata:
  name: checkout-api-production-http-8081
  labels:
    nullplatform.io/stable-service: "true"
spec:
  hostnames:
    - checkout-api-production.apps.svc.cluster.local
    - checkout-api-production.apps.svc
    - checkout-api-production.apps
YAML
  kubectl() {
    echo "$*" >> "$KUBECTL_LOG"
    case "$2 $*" in
      "gateway "*"-o name"*) echo "gateway.gateway.networking.k8s.io/$3" ;;
      "gateway "*"-o json"*) echo '{"spec":{"listeners":[{"name":"in-cluster-8080","hostname":"*.svc.cluster.local"},{"name":"in-cluster-8081"}]}}' ;;
      "service "*) echo "Error from server (NotFound): services \"$3\" not found" >&2; return 1 ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "📋 checkout-api-production-http-8080 keeps only the full name: its listener only takes *.svc.cluster.local (nullplatform-base before 2.48.0)"
  assert_equal "$(yq -N '.metadata.name + ": " + (.spec.hostnames | join(","))' "$INGRESS_FILE")" "checkout-api-production-http-8080: checkout-api-production.apps.svc.cluster.local
checkout-api-production-http-8081: checkout-api-production.apps.svc.cluster.local,checkout-api-production.apps.svc,checkout-api-production.apps"
  run grep -c "get httproute -A" "$KUBECTL_LOG"
  assert_equal "$output" "0"
}

bare_setup() {
  cat > "$INGRESS_FILE" <<'YAML'
kind: HTTPRoute
metadata:
  name: checkout-api-production-http-8080
  labels:
    nullplatform.io/stable-service: "true"
spec:
  hostnames:
    - checkout-api-production.apps.svc.cluster.local
    - checkout-api-production.apps
    - checkout-api-production
YAML
  kubectl() {
    case "$1 $2 $*" in
      "get gateway "*"-o name"*) echo "gateway.gateway.networking.k8s.io/$3" ;;
      "get gateway "*"-o json"*) jq -n --argjson names "$LISTENERS_FIXTURE" '{spec: {listeners: [$names[] | {name: .}]}}' ;;
      "get httproute "*)
        [ -n "${ROUTES_FORBIDDEN:-}" ] && { echo "Error from server (Forbidden): httproutes is forbidden at the cluster scope" >&2; return 1; }
        echo "${ROUTES_FIXTURE:-{\"items\":[]}}" ;;
      "get service "*) echo "Error from server (NotFound): services \"$3\" not found" >&2; return 1 ;;
    esac
  }
  export -f kubectl
}

hostnames() {
  yq -N '.spec.hostnames | join(",")' "$INGRESS_FILE"
}

@test "service_to_service: keeps the bare name when no other namespace uses it" {
  bare_setup
  export ROUTES_FIXTURE='{"items":[{"metadata":{"namespace":"apps","labels":{"scope_id":"123"}},"spec":{"hostnames":["checkout-api-production"]}}]}'

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$(hostnames)" "checkout-api-production.apps.svc.cluster.local,checkout-api-production.apps,checkout-api-production"
}

@test "service_to_service: fails when another namespace already uses the bare name, naming its scope" {
  bare_setup
  export ROUTES_FIXTURE='{"items":[{"metadata":{"namespace":"payments","labels":{"scope_id":"999","scope":"production","application":"checkout-api"}},"spec":{"hostnames":["checkout-api-production.payments","checkout-api-production"]}}]}'

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Cluster-local URL name 'checkout-api-production' is already used by scope 'production' of application 'checkout-api' (scope_id=999, namespace payments)
🔧 How to fix:
   - Set a Cluster-local URL name in this scope's ADVANCED settings"
}

@test "service_to_service: fails when it cannot check other namespaces for the bare name" {
  bare_setup
  export ROUTES_FORBIDDEN=1

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Could not check whether another namespace uses the cluster-local URL name 'checkout-api-production': Error from server (Forbidden): httproutes is forbidden at the cluster scope"
}

@test "service_to_service: a rollback leaves out a bare name another namespace uses and only warns" {
  bare_setup
  export SERVICE_TO_SERVICE_WARN_ONLY=true
  export ROUTES_FIXTURE='{"items":[{"metadata":{"namespace":"payments","labels":{"scope_id":"999","scope":"production","application":"checkout-api"}},"spec":{"hostnames":["checkout-api-production"]}}]}'

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "⚠️  Cluster-local URL name 'checkout-api-production' is already used by scope 'production' of application 'checkout-api' (scope_id=999, namespace payments); rolling back without 'checkout-api-production', the cluster-local URL works with 'checkout-api-production.apps' and longer names"
  assert_equal "$(hostnames)" "checkout-api-production.apps.svc.cluster.local,checkout-api-production.apps"
}
