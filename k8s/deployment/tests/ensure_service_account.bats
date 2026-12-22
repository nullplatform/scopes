#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/ensure_service_account - the service account of a
# scope created before it had one (IAM.MODE gke, or no IAM) is built on its
# deployment
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export SCRIPT="$BATS_TEST_DIRNAME/../ensure_service_account"
  export SCOPE_ID="555"
  export K8S_NAMESPACE="nullplatform"
  export OUTPUT_DIR="$(mktemp -d)"
  export SERVICE_ACCOUNT_TEMPLATE="/templates/service-account.yaml.tpl"
  export CONTEXT='{"scope":{"id":"555","dimensions":{"environment":"Staging"}},"application":{"id":"123"}}'

  # No service account yet: the scope predates gke mode. An apply keeps a copy
  # of the manifest, to assert on it.
  export APPLIED="$BATS_TEST_TMPDIR/applied.json"
  kubectl() { if [ "$1" = "apply" ]; then cp "$3" "$APPLIED"; fi; return 0; }
  export -f kubectl
  # Write the context gomplate would render, to assert on it.
  gomplate() {
    local ctx out
    while [ $# -gt 0 ]; do
      case "$1" in
        -c) ctx="${2#.=}"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    cp "$ctx" "$out"
  }
  export -f gomplate
  aws() { echo "aws must not be called" >&2; return 1; }
  export -f aws
}

teardown() {
  /bin/rm -rf "$OUTPUT_DIR" 2>/dev/null || true
}

@test "ensure_service_account: IAM disabled applies nullplatform-scope-<scope id> and leaves no manifest for the apply step" {
  export IAM='{"ENABLED":false}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$output" "✅ Service account 'nullplatform/nullplatform-scope-555' applied"
  assert_equal "$(jq -r .service_account_name "$APPLIED")" "nullplatform-scope-555"
  assert_equal "$(jq -r .k8s_namespace "$APPLIED")" "nullplatform"
  assert_equal "$(jq -r .iam_mode "$APPLIED")" "none"
  assert_equal "$(jq -r .role_arn "$APPLIED")" ""
  assert_equal "$(ls "$OUTPUT_DIR" | wc -l | tr -d ' ')" "0"
}

@test "ensure_service_account: IAM not set applies the scope's service account" {
  unset IAM
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_equal "$(jq -r .service_account_name "$APPLIED")" "nullplatform-scope-555"
}

@test "ensure_service_account: IAM disabled and a service account that cannot be applied fails the deployment" {
  export IAM='{"ENABLED":false}'
  kubectl() { echo "forbidden" >&2; return 1; }
  export -f kubectl
  run bash -c 'source "$SCRIPT"; echo "the next step ran"'
  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to apply service account 'nullplatform/nullplatform-scope-555': forbidden"
  [[ "$output" != *"the next step ran"* ]]
  assert_equal "$(ls "$OUTPUT_DIR" | wc -l | tr -d ' ')" "0"
}

@test "ensure_service_account: irsa mode builds nothing and calls no aws" {
  export IAM='{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_equal "$(ls "$OUTPUT_DIR" | wc -l | tr -d ' ')" "0"
}

@test "ensure_service_account: gke mode builds np-<app>-<env> in the deployment's namespace" {
  export IAM='{"ENABLED":true,"MODE":"gke","DIMENSION":"environment"}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  local file="$APPLIED"
  [ -f "$file" ]
  assert_equal "$(jq -r .service_account_name "$file")" "np-123-staging"
  assert_equal "$(jq -r .k8s_namespace "$file")" "nullplatform"
  assert_equal "$(jq -r .iam_mode "$file")" "gke"
  assert_equal "$(jq -r .gke_environment "$file")" "staging"
}

@test "ensure_service_account: gke mode keeps a namespace the context already has" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  export CONTEXT='{"k8s_namespace":"apps","scope":{"id":"555","dimensions":{"environment":"dev"}},"application":{"id":"123"}}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_equal "$(jq -r .k8s_namespace "$APPLIED")" "apps"
}

@test "ensure_service_account: gke mode refuses a service account of another application" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  kubectl() { echo '{"metadata":{"labels":{"application_id":"999","environment":"staging"}}}'; }
  export -f kubectl
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "1"
}

@test "ensure_service_account: a missing dimension fails the deployment with a clear error" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  export CONTEXT='{"scope":{"id":"555","dimensions":{}},"application":{"id":"123"}}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "1"
}

@test "ensure_service_account: leaves the shell options and ACTION of the next steps as they were" {
  for iam in '{"ENABLED":false}' '{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}' '{"ENABLED":true,"MODE":"gke"}'; do
    export IAM="$iam"
    run bash -c 'export ACTION=apply; before="$-:$SHELLOPTS"; source "$SCRIPT"; echo "options:$([ "$-:$SHELLOPTS" = "$before" ] && echo same || echo "changed to $-:$SHELLOPTS")"; echo "action:$ACTION"; false; echo "a failing command did not stop the next step"'
    assert_equal "$status" "0"
    assert_contains "$output" "options:same"
    assert_contains "$output" "action:apply"
    assert_contains "$output" "a failing command did not stop the next step"
  done
}

@test "ensure_service_account: gke mode applies the service account and leaves no manifest for the apply step" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  [ -f "$APPLIED" ]
  assert_contains "$output" "✅ Service account 'nullplatform/np-123-staging' applied"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

@test "ensure_service_account: a service account that cannot be applied fails the deployment and leaves nothing behind for a rollback" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  kubectl() { if [ "$1" = "apply" ]; then echo "forbidden" >&2; return 1; fi; return 0; }
  export -f kubectl
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to apply service account 'nullplatform/np-123-staging': forbidden"
  assert_contains "$output" "Check that the agent can create and patch serviceaccounts in 'nullplatform'"
  assert_equal "$(ls "$OUTPUT_DIR")" ""

  # The rollback's apply step runs over the same directory and applies the rest.
  echo "apiVersion: v1" > "$OUTPUT_DIR/ingress-555-8.yaml"
  export KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log"
  kubectl() { basename "$3" >> "$KUBECTL_LOG"; return 0; }
  export -f kubectl
  ACTION=apply DRY_RUN=false SERVICE_PATH="$PROJECT_ROOT/k8s" MANIFEST_BACKUP='{"ENABLED":"false"}' run bash "$PROJECT_ROOT/k8s/apply_templates"
  assert_equal "$status" "0"
  assert_equal "$(cat "$KUBECTL_LOG")" "ingress-555-8.yaml"
}
