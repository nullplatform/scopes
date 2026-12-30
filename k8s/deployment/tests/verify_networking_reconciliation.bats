#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/verify_networking_reconciliation - networking verify
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export SERVICE_PATH="$PROJECT_ROOT/k8s"

  # Mock the sourced scripts
  export INGRESS_RECONCILIATION_CALLED="false"
  export HTTP_ROUTE_RECONCILIATION_CALLED="false"

  for helper in np_scope_step_begin np_scope_step_end np_scope_step_timeout np_scope_wait_heartbeat np_scope_explain np_scope_output np_scope_consumes np_scope_progress np_scope_failure; do
    eval "$helper() { :; }"
    export -f "$helper"
  done
}

teardown() {
  unset DNS_TYPE
}

# =============================================================================
# Route kind routing
# =============================================================================
@test "verify_networking_reconciliation: an Ingress scope verifies its Ingress" {
  export DNS_TYPE="route53"
  export INGRESS_TEMPLATE="$PROJECT_ROOT/k8s/deployment/templates/initial-ingress.yaml.tpl"

  local bg_context='{"scope":{"slug":"my-app","domain":"app.example.com"},"deployment":{"strategy":"blue_green"}}'

  run bash -c "
    kubectl() { return 0; }
    export -f kubectl
    export ALB_RECONCILIATION_ENABLED='false'
    export CONTEXT='$bg_context'
    source '$BATS_TEST_DIRNAME/../verify_networking_reconciliation'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Verifying networking reconciliation for route kind: Ingress"
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "⚠️ Skipping ALB verification (ALB access needed for blue-green traffic validation)"
}

@test "verify_networking_reconciliation: skips when there is no route manifest" {
  export DNS_TYPE="route53"

  run bash "$BATS_TEST_DIRNAME/../verify_networking_reconciliation"

  [ "$status" -eq 0 ]
  assert_equal "$output" "🔍 Verifying networking reconciliation for route kind: unknown
⚠️ No HTTPRoute or Ingress in the route manifest, skipping networking verification"
}

@test "verify_networking_reconciliation: an HTTPRoute scope verifies its HTTPRoutes whatever the DNS type" {
  export SCOPE_ID="123" K8S_NAMESPACE="nullplatform" MAX_WAIT_SECONDS="10" CHECK_INTERVAL="10"
  export CONTEXT='{"scope":{"slug":"my-app","id":"123","domain":"app.example.com"}}'
  export INGRESS_TEMPLATE="$PROJECT_ROOT/k8s/deployment/templates/istio/initial-httproute.yaml.tpl"

  for dns in route53 azure external_dns; do
    export DNS_TYPE="$dns"
    run bash -c "
      kubectl() {
        echo '{\"status\":{\"parents\":[{\"conditions\":[{\"type\":\"Accepted\",\"status\":\"True\",\"reason\":\"Accepted\"},{\"type\":\"ResolvedRefs\",\"status\":\"True\",\"reason\":\"ResolvedRefs\"}]}]}}'
      }
      export -f kubectl
      sleep() { return 0; }
      export -f sleep
      source '$BATS_TEST_DIRNAME/../verify_networking_reconciliation'
    "
    [ "$status" -eq 0 ] || return 1
    assert_equal "$output" "🔍 Verifying networking reconciliation for route kind: HTTPRoute
🔍 Verifying HTTPRoute reconciliation...
📋 HTTPRoute: null | Namespace: nullplatform | Timeout: 10s
✅ HTTPRoute successfully reconciled (Accepted: True, ResolvedRefs: True)
✅ Gateways: nullplatform/null" || return 1
  done
}

@test "verify_networking_reconciliation: the rendered file wins over the template" {
  export DNS_TYPE="external_dns" CONTEXT='{"scope":{"slug":"my-app","domain":"app.example.com"},"deployment":{"strategy":"blue_green"}}'
  export INGRESS_TEMPLATE="$PROJECT_ROOT/k8s/deployment/templates/istio/initial-httproute.yaml.tpl"
  export INGRESS_FILE="$BATS_TEST_TMPDIR/ingress.yaml"
  printf 'apiVersion: networking.k8s.io/v1\nkind: Ingress\n' > "$INGRESS_FILE"

  run bash -c "
    kubectl() { return 0; }
    export -f kubectl
    export ALB_RECONCILIATION_ENABLED=false
    source '$BATS_TEST_DIRNAME/../verify_networking_reconciliation'
  "

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Verifying networking reconciliation for route kind: Ingress
🔍 Verifying ingress reconciliation...
📋 Ingress: null | Namespace:  | Timeout: 120s
⚠️ Skipping ALB verification (ALB access needed for blue-green traffic validation)
EOF
)
  assert_equal "$output" "$expected"
}
