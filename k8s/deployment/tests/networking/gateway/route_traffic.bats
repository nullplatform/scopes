#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/networking/gateway/route_traffic - ingress creation
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export OUTPUT_DIR="$BATS_TEST_TMPDIR"
  export SCOPE_ID="scope-123"
  export DEPLOYMENT_ID="deploy-456"
  export INGRESS_VISIBILITY="internet-facing"
  export TEMPLATE="$BATS_TEST_TMPDIR/template.yaml"
  export SERVICE_PATH="$PROJECT_ROOT/k8s"

  export CONTEXT='{
    "scope": {
      "slug": "my-app",
      "domain": "app.example.com"
    },
    "deployment": {
      "id": "deploy-456"
    }
  }'

  # Create a mock template
  echo 'apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ .scope.slug }}-ingress' > "$TEMPLATE"

  # Mock gomplate
  gomplate() {
    local context_file=""
    local template_file=""
    local out_file=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -c) context_file="$2"; shift 2 ;;
        --file) template_file="$2"; shift 2 ;;
        --out) out_file="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    # Write mock output
    echo "# Generated ingress" > "$out_file"
    return 0
  }
  export -f gomplate

  for helper in np_scope_step_begin np_scope_step_end np_scope_explain np_scope_input np_scope_output np_scope_consumes np_scope_failure; do
    eval "$helper() { :; }"
    export -f "$helper"
  done
}

teardown() {
  unset CONTEXT
  unset -f gomplate
}

# =============================================================================
# Success Case
# =============================================================================
@test "route_traffic: succeeds with all expected logging" {
  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Creating internet-facing ingress..."
  assert_contains "$output" "📋 Scope: scope-123 | Deployment: deploy-456"
  assert_contains "$output" "📋 Template: $TEMPLATE"
  assert_contains "$output" "📋 Output: $OUTPUT_DIR/ingress-scope-123-deploy-456.yaml"
  assert_contains "$output" "📝 Building ingress template..."
  assert_contains "$output" "✅ Ingress template created: $OUTPUT_DIR/ingress-scope-123-deploy-456.yaml"
}

@test "route_traffic: displays correct visibility type for internal" {
  export INGRESS_VISIBILITY="internal"

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Creating internal ingress..."
}

@test "route_traffic: generates ingress file and cleans up context" {
  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  [ -f "$OUTPUT_DIR/ingress-$SCOPE_ID-$DEPLOYMENT_ID.yaml" ]
  [ ! -f "$OUTPUT_DIR/context-$SCOPE_ID-$DEPLOYMENT_ID.json" ]
}

# =============================================================================
# Error Cases
# =============================================================================
@test "route_traffic: fails with full troubleshooting when gomplate fails" {
  gomplate() {
    echo "template: template.yaml:5: function 'undefined' not defined" >&2
    return 1
  }
  export -f gomplate

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Creating internet-facing ingress..."
  assert_contains "$output" "📝 Building ingress template..."
  assert_contains "$output" "❌ Failed to build ingress template"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "- Template file does not exist or is invalid"
  assert_contains "$output" "- Scope attributes may be missing"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "- Verify template exists: ls -la $TEMPLATE"
  assert_contains "$output" "- Verify that your scope has all required attributes"
}

@test "route_traffic: cleans up context file on gomplate failure" {
  gomplate() {
    return 1
  }
  export -f gomplate

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 1 ]
  [ ! -f "$OUTPUT_DIR/context-$SCOPE_ID-$DEPLOYMENT_ID.json" ]
}

# =============================================================================
# Integration Tests
# =============================================================================
@test "route_traffic: calls gomplate with correct context file" {
  CAPTURED_CONTEXT=""
  gomplate() {
    while [[ $# -gt 0 ]]; do
      case "$1" in
        -c) CAPTURED_CONTEXT="$2"; shift 2 ;;
        --out) echo "# Generated" > "$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    return 0
  }
  export -f gomplate
  export CAPTURED_CONTEXT

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
}

@test "route_traffic: validates the gateways when the manifest is an HTTPRoute" {
  gomplate() {
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --out) printf 'apiVersion: gateway.networking.k8s.io/v1\nkind: HTTPRoute\n' > "$2"; shift 2 ;;
        *) shift ;;
      esac
    done
  }
  kubectl() { echo "$*" >> "$BATS_TEST_TMPDIR/kubectl.log"; }
  export -f gomplate kubectl
  export CONTEXT='{"gateways": [{"name": "gateway-public", "namespace": "gateways"}, {"name": "partners", "namespace": "edge"}]}'

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<EOF
🔍 Creating internet-facing ingress...
📋 Scope: scope-123 | Deployment: deploy-456
📋 Template: $BATS_TEST_TMPDIR/template.yaml
📋 Output: $BATS_TEST_TMPDIR/ingress-scope-123-deploy-456.yaml
📝 Building ingress template...
✅ Ingress template created: $BATS_TEST_TMPDIR/ingress-scope-123-deploy-456.yaml
🔍 Validating gateways referenced by the HTTPRoute...
✅ Gateway 'gateways/gateway-public' exists
✅ Gateway 'edge/partners' exists
✅ All gateways exist: gateways/gateway-public, edge/partners
EOF
)
  assert_equal "$output" "$expected"
  assert_equal "$(cat "$BATS_TEST_TMPDIR/kubectl.log")" "get gateway gateway-public -n gateways -o name
get gateway partners -n edge -o name
get service,httproute -n  -l nullplatform.io/stable-service=true,scope_id=scope-123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{\"\\n\"}{end}"
}

@test "route_traffic: fails when a gateway of the HTTPRoute does not exist" {
  gomplate() {
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --out) printf 'apiVersion: gateway.networking.k8s.io/v1\nkind: HTTPRoute\n' > "$2"; shift 2 ;;
        *) shift ;;
      esac
    done
  }
  kubectl() {
    [ "$3" = "partners" ] || return 0
    echo 'Error from server (NotFound): gateways.gateway.networking.k8s.io "partners" not found' >&2
    return 1
  }
  export -f gomplate kubectl
  export CONTEXT='{"gateways": [{"name": "gateway-public", "namespace": "gateways"}, {"name": "partners", "namespace": "edge"}]}'

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Gateways not found: edge/partners"
}

@test "route_traffic: does not look up gateways for an Ingress manifest" {
  kubectl() { echo "$*" >> "$BATS_TEST_TMPDIR/kubectl.log"; }
  export -f kubectl

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  [ ! -f "$BATS_TEST_TMPDIR/kubectl.log" ]
  [[ "$output" != *"Validating gateways referenced by the HTTPRoute"* ]] || false
}

@test "route_traffic: keeps stale service-to-service objects while blue still serves" {
  gomplate() {
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --out) printf 'apiVersion: gateway.networking.k8s.io/v1\nkind: HTTPRoute\n' > "$2"; shift 2 ;;
        *) shift ;;
      esac
    done
  }
  kubectl() { echo "$*" >> "$BATS_TEST_TMPDIR/kubectl.log"; }
  export -f gomplate kubectl
  export CONTEXT='{"gateways": [{"name": "gateway-public", "namespace": "gateways"}]}'
  export SERVICE_TO_SERVICE_KEEP_PREVIOUS=true

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
get gateway gateway-public -n gateways -o name
get service,httproute -n  -l nullplatform.io/stable-service=true,scope_id=scope-123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}
EOF
)
  assert_equal "$(cat "$BATS_TEST_TMPDIR/kubectl.log")" "$expected"
}

@test "route_traffic: only blue-green start and switch keep the previous service-to-service state" {
  local workflows="$PROJECT_ROOT/k8s/deployment/workflows"
  for wf in blue_green switch_traffic; do
    assert_equal "$(yq '.configuration.SERVICE_TO_SERVICE_KEEP_PREVIOUS' "$workflows/$wf.yaml")" "true" || return 1
  done
  for wf in initial finalize rollback; do
    assert_equal "$(yq '.configuration.SERVICE_TO_SERVICE_KEEP_PREVIOUS' "$workflows/$wf.yaml")" "null" || return 1
  done
}

# =============================================================================
# Service-to-service templates
# =============================================================================
s2s_setup() {
  mkdir -p "$BATS_TEST_TMPDIR/istio"
  export TEMPLATE="$BATS_TEST_TMPDIR/istio/initial-httproute.yaml.tpl"
  echo 'kind: HTTPRoute' > "$TEMPLATE"
  export SERVICE_TO_SERVICE_SERVICE_PATH="$BATS_TEST_TMPDIR/istio/s2s-service.yaml.tpl"
  export SERVICE_TO_SERVICE_TEMPLATE="$BATS_TEST_TMPDIR/istio/s2s-routes.yaml.tpl"
  export SERVICE_TO_SERVICE_METADATA_PATH="$BATS_TEST_TMPDIR/istio/s2s-metadata.tpl"
  touch "$SERVICE_TO_SERVICE_SERVICE_PATH" "$SERVICE_TO_SERVICE_TEMPLATE" "$SERVICE_TO_SERVICE_METADATA_PATH"
  validate_gateways_stub="$BATS_TEST_TMPDIR/k8s/deployment/networking/gateway"
  mkdir -p "$validate_gateways_stub"
  touch "$validate_gateways_stub/validate_gateways" "$validate_gateways_stub/cleanup_service_to_service"
  export SERVICE_PATH="$BATS_TEST_TMPDIR/k8s"
  # The main template goes to --out; the service-to-service ones to stdout, named after the file.
  gomplate() {
    local template_file="" out_file=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --file) template_file="$2"; shift 2 ;;
        --out) out_file="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    if [[ -n "$out_file" ]]; then printf 'kind: HTTPRoute\nmetadata:\n  name: main' > "$out_file"; return 0; fi
    [[ -n "${S2S_GOMPLATE_FAIL:-}" ]] && { echo "boom"; return 1; }
    [[ -n "${S2S_EMPTY:-}" ]] && { echo "  "; return 0; }
    echo "name: $(basename "$template_file")"
  }
  export -f gomplate
}

@test "route_traffic: appends the service-to-service Service and routes after the Istio routes" {
  s2s_setup

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$OUTPUT_DIR/ingress-scope-123-deploy-456.yaml")" "kind: HTTPRoute
metadata:
  name: main
---
name: s2s-service.yaml.tpl
---
name: s2s-routes.yaml.tpl"
}

@test "route_traffic: adds nothing when the service-to-service templates render empty" {
  s2s_setup
  export S2S_EMPTY=1

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$OUTPUT_DIR/ingress-scope-123-deploy-456.yaml")" "kind: HTTPRoute
metadata:
  name: main"
}

@test "route_traffic: skips the service-to-service templates for non-Istio routes" {
  s2s_setup
  export TEMPLATE="$BATS_TEST_TMPDIR/template.yaml"

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$OUTPUT_DIR/ingress-scope-123-deploy-456.yaml")" "kind: HTTPRoute
metadata:
  name: main"
}

@test "route_traffic: fails naming the service-to-service template that does not render" {
  s2s_setup
  export S2S_GOMPLATE_FAIL=1

  run bash "$PROJECT_ROOT/k8s/deployment/networking/gateway/route_traffic"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Failed to build the service-to-service template $SERVICE_TO_SERVICE_SERVICE_PATH: boom"
}
