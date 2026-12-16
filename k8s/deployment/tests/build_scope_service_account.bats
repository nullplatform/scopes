#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/build_scope_service_account - renders the per-scope
# service account on a deployment without changing the shell of the next steps
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export SCRIPT="$BATS_TEST_DIRNAME/../build_scope_service_account"
  export SCOPE_ID="4"
  export OUTPUT_DIR="$(mktemp -d)"
  export SERVICE_ACCOUNT_TEMPLATE="$PROJECT_ROOT/k8s/scope/templates/service-account.yaml.tpl"
  export SA_FILE="$OUTPUT_DIR/service_account-$SCOPE_ID.yaml"
  export IAM='{"ENABLED":false}'
  export CONTEXT="$(sa_context true)"

  # The service account does not exist yet
  kubectl() { return 0; }
  export -f kubectl
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f aws
}

teardown() {
  rm -rf "$OUTPUT_DIR"
}

sa_context() {
  jq -n --argjson enabled "$1" '{
    k8s_namespace: "apps-ns",
    account: {slug: "acc", id: 1},
    application: {slug: "app", id: 2},
    namespace: {slug: "ns", id: 3},
    scope: {slug: "scope-a", id: 4, dimensions: {environment: "dev"}},
    k8s_modifiers: {},
    service_account: {enabled: $enabled, name: "app-4"}
  }'
}

@test "build_scope_service_account: renders the per-scope service account" {
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_equal "$(yq -r '.metadata.name' "$SA_FILE")" "app-4"
  assert_equal "$(yq -r '.metadata.namespace' "$SA_FILE")" "apps-ns"
  assert_equal "$(yq -r '.metadata.labels.scope_id' "$SA_FILE")" "4"
}

@test "build_scope_service_account: renders nothing when the feature is off or IAM owns the service account" {
  export CONTEXT="$(sa_context false)"
  for iam in '{"ENABLED":false}' '{"ENABLED":true,"PREFIX":"p"}' '{"ENABLED":true,"MODE":"gke"}'; do
    export IAM="$iam"
    run bash -c 'source "$SCRIPT"'
    assert_equal "$status" "0" "$iam"
    assert_equal "$(ls "$OUTPUT_DIR")" "" "$iam"
  done
}

@test "build_scope_service_account: a service account of another scope fails the deployment" {
  kubectl() { echo '{"metadata":{"labels":{"scope_id":"999"}}}'; }
  export -f kubectl
  run bash -c 'source "$SCRIPT"; echo "next step ran"'
  assert_equal "$status" "1"
  assert_contains "$output" "belongs to scope 999"
  [[ "$output" != *"next step ran"* ]] || false
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

@test "build_scope_service_account: leaves the shell options, ACTION and mode of the next steps as they were" {
  for enabled in true false; do
    export CONTEXT="$(sa_context "$enabled")"
    run bash -c 'export ACTION=apply; before="$-:$SHELLOPTS"; source "$SCRIPT"; echo "options:$([ "$-:$SHELLOPTS" = "$before" ] && echo same || echo "changed to $-:$SHELLOPTS")"; echo "action:$ACTION mode:[${SERVICE_ACCOUNT_MODE:-}]"; false; echo "a failing command did not stop the next step"'
    assert_equal "$status" "0"
    assert_contains "$output" "options:same"
    assert_contains "$output" "action:apply mode:[]"
    assert_contains "$output" "a failing command did not stop the next step"
  done
}
