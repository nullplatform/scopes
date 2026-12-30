#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log
  source "$PROJECT_ROOT/k8s/utils/get_config_value"
  source "$PROJECT_ROOT/k8s/naming/resolve_names"
  source "$PROJECT_ROOT/k8s/scope/networking/resolve_service_to_service"

  export CONTEXT="$(jq '. + {k8s_namespace: "nullplatform", gateway_namespace: "gateways"}
    | .providers["container-orchestration"].gateway.service_to_service_enabled = true' \
    "$PROJECT_ROOT/k8s/naming/tests/fixtures/context-normal.json")"
  unset K8S_NAMESPACE
  export GATEWAY_NAME=gateway-private SCOPE_VISIBILITY=private
  export KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log"
}

@test "service_to_service: leaves the context as is when disabled" {
  export CONTEXT="$(jq 'del(.providers["container-orchestration"].gateway.service_to_service_enabled)' <<< "$CONTEXT")"
  kubectl() { echo "$*" >> "$KUBECTL_LOG"; }

  run resolve_service_to_service

  [ "$status" -eq 0 ]
  assert_equal "$(echo "$output" | tail -n +2 | jq -S .)" "$(jq -S . <<< "$CONTEXT")"
  assert_equal "$(echo "$output" | head -1)" "🔍 Cluster-local URLs are off (gateway.service_to_service_enabled in the container-orchestration provider)"
  [ ! -e "$KUBECTL_LOG" ]
}

@test "service_to_service: names the URL {app}-{scope}" {
  kubectl() { echo ""; }
  assert_equal "$(resolve_service_to_service | jq -c '[.names.stable_service, .service_to_service.hostnames]')" \
    '["checkout-api-production",["checkout-api-production.nullplatform.svc.cluster.local","checkout-api-production.nullplatform.svc","checkout-api-production.nullplatform","checkout-api-production"]]'
}

@test "service_to_service: uses the scope's private gateway" {
  kubectl() { echo ""; }
  assert_equal "$(resolve_service_to_service | jq -c '.service_to_service | [.gateway_name, .gateway_host, .listener_prefix]')" \
    '["gateway-private","gateway-private-istio.gateways.svc.cluster.local","in-cluster-"]'
}

@test "service_to_service: trims long slugs to the 63-character Service name limit" {
  export CONTEXT="$(jq '.application.slug = ("a" * 50) | .scope.slug = ("b" * 50)' <<< "$CONTEXT")"
  kubectl() { echo ""; }
  assert_equal "$(resolve_service_to_service | jq -r .names.stable_service)" "$(printf 'a%.0s' {1..31})-$(printf 'b%.0s' {1..31})"
}

@test "service_to_service: keeps the existing name found by its labels instead of renaming it" {
  kubectl() { echo "$*" >> "$KUBECTL_LOG"; echo "checkout-old"; }
  assert_equal "$(resolve_service_to_service 2>/dev/null | jq -r .names.stable_service)" "checkout-old"
  assert_equal "$(cat "$KUBECTL_LOG")" "get service -n nullplatform -l nullplatform.io/stable-service=true,scope_id=123456,!nullplatform.io/stable-service-custom -o jsonpath={.items[*].metadata.name}"
}

@test "service_to_service: fails loudly when the lookup fails, instead of computing a fresh name" {
  kubectl() { echo "Error from server (Forbidden): ..."; return 1; }

  run resolve_service_to_service

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
❌ Could not check the cluster for the scope's existing cluster-local URL name

💡 Possible causes:
   - The cluster API server is unreachable
   - RBAC denies reading service in namespace 'nullplatform'
🔧 How to fix:
   • Verify cluster connectivity and RBAC for service
   • Retry once the API server is reachable
EOF
)
  assert_equal "$output" "$expected"
}

@test "service_to_service: a custom name from the scope is used as is, without looking up the cluster" {
  export CONTEXT="$(jq '.scope.capabilities.service_to_service_name = "checkout"' <<< "$CONTEXT")"
  kubectl() { echo "$*" >> "$KUBECTL_LOG"; }
  assert_equal "$(resolve_service_to_service | jq -r .names.stable_service)" "checkout"
  [ ! -e "$KUBECTL_LOG" ]
}
