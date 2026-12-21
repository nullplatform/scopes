#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/ensure_service_account - the service account (and,
# on AWS, the IAM role) of a scope created before IAM was turned on is built on
# its deployment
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

# aws for a scope with no role yet: records the calls, creates the role.
aws_without_role() {
  export AWS_LOG="$BATS_TEST_TMPDIR/aws.log"
  export ROLE_CREATED="$BATS_TEST_TMPDIR/role-created"
  : > "$AWS_LOG"
  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"eks describe-cluster"*) echo "https://oidc.eks.us-east-1.amazonaws.com/id/ABCDEF1234567890" ;;
      *"sts get-caller-identity"*) echo "123456789012" ;;
      *"iam get-role"*"--query Role.Arn"*)
        echo "arn:aws:iam::123456789012:role/nullplatform/custom-scopes/p-555" ;;
      *"iam get-role"*)
        if [ -f "$ROLE_CREATED" ]; then
          echo '{"Role":{"Arn":"arn:aws:iam::123456789012:role/nullplatform/custom-scopes/p-555","Tags":[{"Key":"scope_id","Value":"555"}],"AssumeRolePolicyDocument":{"Statement":[{"Principal":{"Federated":"arn:aws:iam::123456789012:oidc-provider/oidc.eks.us-east-1.amazonaws.com/id/ABCDEF1234567890"},"Condition":{"StringEquals":{"oidc.eks.us-east-1.amazonaws.com/id/ABCDEF1234567890:sub":"system:serviceaccount:nullplatform:p-555"}}}]}}}'
        else
          echo "An error occurred (NoSuchEntity) when calling the GetRole operation: The role cannot be found." >&2
          return 254
        fi ;;
      *"iam create-role"*)
        if [ -f "$ROLE_CREATED" ]; then
          echo "An error occurred (EntityAlreadyExists) when calling the CreateRole operation" >&2
          return 254
        fi
        touch "$ROLE_CREATED"
        echo '{"Role":{"Arn":"arn:aws:iam::123456789012:role/nullplatform/custom-scopes/p-555"}}' ;;
      *) return 0 ;;
    esac
  }
  export -f aws
}

@test "ensure_service_account: irsa mode creates the role a scope has not got yet and applies its service account" {
  aws_without_role
  export CLUSTER_NAME="test-cluster"
  export CONTEXT='{"scope":{"id":"555","slug":"s","dimensions":null},"application":{"id":"123","slug":"a"},"account":{"id":"1","slug":"acc","organization_id":"9"},"namespace":{"id":"2","slug":"ns"}}'
  export IAM='{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$AWS_LOG")" "iam create-role --role-name p-555 --path /nullplatform/custom-scopes/"
  assert_equal "$(jq -r .service_account_name "$APPLIED")" "p-555"
  assert_equal "$(jq -r .k8s_namespace "$APPLIED")" "nullplatform"
  assert_equal "$(jq -r .role_arn "$APPLIED")" "arn:aws:iam::123456789012:role/nullplatform/custom-scopes/p-555"
  assert_contains "$output" "✅ Service account 'nullplatform/p-555' applied"
  assert_equal "$(ls "$OUTPUT_DIR" | wc -l | tr -d ' ')" "0"
}

@test "ensure_service_account: a scope that has its service account is left as it is" {
  kubectl() {
    echo "$*" >> "$BATS_TEST_TMPDIR/kubectl.log"
    if [ "$1" = "get" ]; then echo "old-prefix-555"; fi
    if [ "$1" = "apply" ]; then cp "$3" "$APPLIED"; fi
    return 0
  }
  export -f kubectl
  export IAM='{"ENABLED":true,"MODE":"pod_identity","PREFIX":"p","ROLE":{"BOUNDARY_ARN":"arn:aws:iam::123456789012:policy/boundary","POLICIES":[]}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$BATS_TEST_TMPDIR/kubectl.log")" "get serviceaccounts -n nullplatform -l scope_id=555"
  [ ! -f "$APPLIED" ]
  [[ "$output" != *"aws must not be called"* ]]
}

@test "ensure_service_account: irsa mode reuses the role of a scope that has no service account" {
  aws_without_role
  touch "$ROLE_CREATED"
  export CLUSTER_NAME="test-cluster"
  export CONTEXT='{"scope":{"id":"555","slug":"s","dimensions":null},"application":{"id":"123","slug":"a"},"account":{"id":"1","slug":"acc","organization_id":"9"},"namespace":{"id":"2","slug":"ns"}}'
  export IAM='{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "0"
  assert_contains "$output" "already exists for scope 555, reusing it"
  assert_equal "$(jq -r .service_account_name "$APPLIED")" "p-555"
}

@test "ensure_service_account: a role that cannot be created fails the deployment before any service account" {
  aws_without_role
  aws() {
    case "$*" in
      *"eks describe-cluster"*) echo "https://oidc.eks.us-east-1.amazonaws.com/id/ABCDEF1234567890" ;;
      *"sts get-caller-identity"*) echo "123456789012" ;;
      *"iam get-role"*) echo "An error occurred (NoSuchEntity)" >&2; return 254 ;;
      *"iam create-role"*) echo "An error occurred (AccessDenied) when calling the CreateRole operation" >&2; return 254 ;;
      *) return 0 ;;
    esac
  }
  export -f aws
  export CLUSTER_NAME="test-cluster"
  export CONTEXT='{"scope":{"id":"555","slug":"s","dimensions":null},"application":{"id":"123","slug":"a"},"account":{"id":"1","slug":"acc","organization_id":"9"},"namespace":{"id":"2","slug":"ns"}}'
  export IAM='{"ENABLED":true,"PREFIX":"p","ROLE":{"POLICIES":[]}}'

  run bash -c 'source "$SCRIPT"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to create IAM role 'p-555'"
  [ ! -f "$APPLIED" ]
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
  aws_without_role
  export CLUSTER_NAME="test-cluster"
  export CONTEXT='{"scope":{"id":"555","slug":"s","dimensions":{"environment":"Staging"}},"application":{"id":"123","slug":"a"},"account":{"id":"1","slug":"acc","organization_id":"9"},"namespace":{"id":"2","slug":"ns"}}'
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
