#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/ensure_service_account - the gke service account of
# a scope created before IAM.MODE gke was turned on is built on its deployment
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

@test "ensure_service_account: IAM disabled builds nothing" {
  export IAM='{"ENABLED":false}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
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

@test "ensure_service_account: aks mode federates the managed identity and builds np-<app>-<env> with its client id" {
  export IAM='{"ENABLED":true,"MODE":"aks","AKS":{"RESOURCE_GROUP":"apps-rg","OIDC_ISSUER":"https://oidc.example/cluster-1/"}}'
  source "$PROJECT_ROOT/k8s/utils/tests/azure_arm_mock"
  azure_arm_mock_setup
  export MOCK_IDENTITY_TAGS='{"application_id":"123","environment":"staging"}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  [ -f "$APPLIED" ]
  assert_equal "$(jq -r .service_account_name "$APPLIED")" "np-123-staging"
  assert_equal "$(jq -r .iam_mode "$APPLIED")" "aks"
  assert_equal "$(jq -r .azure_client_id "$APPLIED")" "app-client-id"
  assert_contains "$(grep "^PUT " "$ARM_LOG")" '"subject":"system:serviceaccount:nullplatform:np-123-staging"'
}

@test "ensure_service_account: aks mode stops the deployment when the identity cannot be federated" {
  export IAM='{"ENABLED":true,"MODE":"aks","AKS":{"RESOURCE_GROUP":"apps-rg","OIDC_ISSUER":"https://oidc.example/cluster-1/"}}'
  source "$PROJECT_ROOT/k8s/utils/tests/azure_arm_mock"
  azure_arm_mock_setup
  export MOCK_IDENTITY_TAGS='{"application_id":"123","environment":"staging"}'
  export MOCK_FIC_STATUS=403

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to federate the managed identity 'np-123-staging'"
  [ ! -f "$APPLIED" ]
}
