#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/ensure_service_account - the service account of a
# scope created before it had one (IAM.MODE gke or azure, or no IAM) is built,
# and in gke and azure published, on its deployment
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
  export TRACE_LOG="$BATS_TEST_TMPDIR/trace.log"
  np_scope_step_begin() { echo "begin $*" >> "$TRACE_LOG"; }
  np_scope_step_end() { echo "end $*" >> "$TRACE_LOG"; }
  export -f np_scope_step_begin np_scope_step_end
}

_mock_aws_role() {
  export CLUSTER_NAME="test-cluster"
  export AWS_LOG="$BATS_TEST_TMPDIR/aws.log"
  export ROLE_CREATED="$BATS_TEST_TMPDIR/role-created"
  export CONTEXT='{
    "scope":{"id":"555","slug":"s","dimensions":{"environment":"Staging"}},
    "application":{"id":"123","slug":"a"},
    "account":{"id":"1","slug":"acc","organization_id":"9"},
    "namespace":{"id":"2","slug":"ns"}
  }'
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"iam get-role"*)
        if [ -f "$ROLE_CREATED" ]; then
          echo "arn:aws:iam::000000000000:role/nullplatform/custom-scopes/p-555"
          return 0
        fi
        echo "An error occurred (NoSuchEntity) when calling the GetRole operation: The role with name p-555 cannot be found." >&2
        return 254
        ;;
      *"eks describe-cluster"*) echo "https://oidc.eks.us-east-1.amazonaws.com/id/EXAMPLE" ;;
      *"sts get-caller-identity"*) echo "000000000000" ;;
      *"iam create-role"*)
        : > "$ROLE_CREATED"
        echo '{"Role":{"Arn":"arn:aws:iam::000000000000:role/nullplatform/custom-scopes/p-555"}}'
        ;;
    esac
  }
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

@test "ensure_service_account: irsa mode with an existing role applies its service account without creating a role" {
  export IAM='{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}'
  _mock_aws_role
  : > "$ROLE_CREATED"
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$output" "✅ Service account 'nullplatform/p-555' applied"
  assert_equal "$(jq -r .role_arn "$APPLIED")" "arn:aws:iam::000000000000:role/nullplatform/custom-scopes/p-555"
  assert_equal "$(jq -r .iam_mode "$APPLIED")" "irsa"
  [[ "$(cat "$AWS_LOG")" != *"create-role"* ]] || false
  [ ! -f "$TRACE_LOG" ]
  assert_equal "$(ls "$OUTPUT_DIR" | wc -l | tr -d ' ')" "0"
}

@test "ensure_service_account: irsa mode on a scope created before IAM was on creates its role and applies its service account" {
  export IAM='{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}'
  _mock_aws_role
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_contains "$output" "📝 IAM role 'p-555' does not exist, creating it"
  assert_contains "$output" "✅ IAM role created successfully"
  assert_contains "$output" "✅ Service account 'nullplatform/p-555' applied"
  assert_equal "$(jq -r .role_arn "$APPLIED")" "arn:aws:iam::000000000000:role/nullplatform/custom-scopes/p-555"
  assert_equal "$(cat "$TRACE_LOG")" "begin create-iam-role --title Create IAM role 'p-555'
end 0"
  assert_equal "$(ls "$OUTPUT_DIR" | wc -l | tr -d ' ')" "0"
}

@test "ensure_service_account: a role that cannot be created fails the deployment before applying anything" {
  export IAM='{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}'
  _mock_aws_role
  aws() {
    case "$*" in
      *"iam get-role"*) echo "An error occurred (NoSuchEntity) when calling the GetRole operation: The role with name p-555 cannot be found." >&2; return 254 ;;
      *"eks describe-cluster"*) echo "https://oidc.eks.us-east-1.amazonaws.com/id/EXAMPLE" ;;
      *"sts get-caller-identity"*) echo "000000000000" ;;
      *"iam create-role"*) echo "An error occurred (AccessDenied) when calling the CreateRole operation" >&2; return 254 ;;
    esac
  }
  export -f aws
  run bash -c 'source "$SCRIPT"; echo "the next step ran"'
  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to create IAM role 'p-555': An error occurred (AccessDenied) when calling the CreateRole operation"
  [[ "$output" != *"the next step ran"* ]] || false
  [ ! -f "$APPLIED" ]
  assert_equal "$(tail -n 1 "$TRACE_LOG")" "end 1"
  assert_equal "$(find "$OUTPUT_DIR" -name '*.yaml' | wc -l | tr -d ' ')" "0"
}

@test "ensure_service_account: gke mode builds the scope's np-scope-<scope id> in the deployment's namespace" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  local file="$APPLIED"
  [ -f "$file" ]
  assert_equal "$(jq -r .service_account_name "$file")" "np-scope-555"
  assert_equal "$(jq -r .k8s_namespace "$file")" "nullplatform"
  assert_equal "$(jq -r .iam_mode "$file")" "gke"
}

@test "ensure_service_account: gke mode keeps a namespace the context already has" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  export CONTEXT='{"k8s_namespace":"apps","scope":{"id":"555","dimensions":{"environment":"dev"}},"application":{"id":"123"}}'
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "0"
  assert_equal "$(jq -r .k8s_namespace "$APPLIED")" "apps"
}

@test "ensure_service_account: gke mode refuses a service account of another application or scope" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  kubectl() { echo '{"metadata":{"labels":{"application_id":"999","scope_id":"555"}}}'; }
  export -f kubectl
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "1"
}

@test "ensure_service_account: a scope id that is not a number fails the deployment with a clear error" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  export SCOPE_ID="test-scope-555"
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "1"
  assert_contains "$output" "IAM.MODE gke needs a numeric scope id"
}

@test "ensure_service_account: leaves the shell options and ACTION of the next steps as they were" {
  _mock_aws_role
  : > "$ROLE_CREATED"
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
  assert_contains "$output" "✅ Service account 'nullplatform/np-scope-555' applied"
  assert_equal "$(ls "$OUTPUT_DIR")" ""
}

@test "ensure_service_account: a service account that cannot be applied fails the deployment and leaves nothing behind for a rollback" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  kubectl() { if [ "$1" = "apply" ]; then echo "forbidden" >&2; return 1; fi; return 0; }
  export -f kubectl
  run bash -c 'source "$SCRIPT"'
  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to apply service account 'nullplatform/np-scope-555': forbidden"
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

_mock_np_service() {
  export NP_LOG="$BATS_TEST_TMPDIR/np.log"
  np() {
    echo "$*" >> "$NP_LOG"
    case "$1 $2" in
      "scope read") echo '{"id":555,"instance_id":"svc-555"}' ;;
      "service patch") [ -n "${MOCK_PATCH_ERROR:-}" ] && { echo "$MOCK_PATCH_ERROR"; return 1; }; echo '{}' ;;
    esac
  }
  np_scope_output() { echo "output $1 $2"; }
  export -f np np_scope_output
}

@test "ensure_service_account: gke mode gives a scope that ran as the shared service account its own on its next deployment, and publishes it" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  _mock_np_service
  kubectl() {
    case "$*" in
      "get serviceaccount np-scope-555 -n nullplatform"*) return 0 ;;
      "apply"*) cp "$3" "$APPLIED" ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_equal "$(jq -r .service_account_name "$APPLIED")" "np-scope-555"
  assert_contains "$output" "✅ Service account 'nullplatform/np-scope-555' applied"
  assert_contains "$(cat "$NP_LOG")" 'service patch --id svc-555 --body {"attributes":{"scope_identity":{"namespace":"nullplatform","name":"np-scope-555"}}}'
  assert_contains "$output" "✅ Published scope identity nullplatform/np-scope-555"
}

@test "ensure_service_account: a failure to publish the scope identity does not fail the deployment" {
  export IAM='{"ENABLED":true,"MODE":"gke"}'
  _mock_np_service
  export MOCK_PATCH_ERROR="forbidden"

  run bash -c 'source "$SCRIPT"; echo "the next step ran"'

  assert_equal "$status" "0"
  assert_contains "$output" "Could not publish the identity of scope 555: forbidden"
  assert_contains "$output" "the next step ran"
}

@test "ensure_service_account: without gke or azure the deployment publishes no scope identity" {
  _mock_np_service
  for iam in '{"ENABLED":false}' '{"ENABLED":true,"MODE":"irsa","PREFIX":"p","ROLE":{"POLICIES":[]}}'; do
    export IAM="$iam"
    _mock_aws_role
    : > "$ROLE_CREATED"
    : > "$NP_LOG"

    run bash -c 'source "$SCRIPT"'

    assert_equal "$status" "0"
    assert_empty "$(cat "$NP_LOG")"
  done
}
