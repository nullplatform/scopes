#!/usr/bin/env bats
# =============================================================================
# Unit tests for the role of a scope as a CloudFormation stack (IAM.STACK):
# iam/create_role and iam/delete_role
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export CREATE="$BATS_TEST_DIRNAME/../../iam/create_role"
  export DELETE="$BATS_TEST_DIRNAME/../../iam/delete_role"

  export SCOPE_ID="123"
  export SERVICE_ACCOUNT_NAME="nullplatform-scopes-123"
  export CLUSTER_NAME="test-cluster"
  export OUTPUT_DIR="$(mktemp -d)"
  export ROLE_STACK_POLL_SECONDS=0
  unset ROLE_STACK_WAIT_SECONDS
  export CONTEXT='{"k8s_namespace": "test-ns", "scope": {"id": "123"}}'
  export IAM='{"ENABLED": "true", "PREFIX": "nullplatform-scopes", "STACK": {"TEMPLATE_URL": "https://example-bucket.s3.us-east-1.amazonaws.com/scope-role.yaml", "ROLE_ARN": "arn:aws:iam::123456789012:role/stack-role"}}'

  # The fake CloudFormation answers describe-stacks with the lines of
  # $STACK_STATES, one per call, repeating the last one. "none" is a stack that
  # does not exist.
  export AWS_LOG="$OUTPUT_DIR/aws.log"
  export STACK_STATES="$OUTPUT_DIR/states"
  export STACK_CALLS="$OUTPUT_DIR/calls"
  echo 0 > "$STACK_CALLS"

  aws() {
    echo "$*" >> "$AWS_LOG"
    case "$*" in
      *"cloudformation describe-stacks"*)
        local n total state
        n=$(($(cat "$STACK_CALLS") + 1)); echo "$n" > "$STACK_CALLS"
        total=$(wc -l < "$STACK_STATES" | tr -d ' ')
        (( n > total )) && n=$total
        state=$(sed -n "${n}p" "$STACK_STATES")
        if [ "$state" = "none" ]; then
          echo "An error occurred (ValidationError) when calling the DescribeStacks operation: Stack with id np-scope-role-123 does not exist" >&2
          return 254
        fi
        echo "$state"
        ;;
      *"cloudformation describe-stack-events"*)
        echo '{"StackEvents": [{"ResourceStatus": "CREATE_FAILED", "ResourceStatusReason": "nullplatform-scopes-123 already exists"}]}'
        ;;
      *"cloudformation create-stack"*)
        if [ -n "${CREATE_STACK_ERROR:-}" ]; then echo "$CREATE_STACK_ERROR" >&2; return 254; fi
        echo '{"StackId": "arn:aws:cloudformation:us-east-1:123456789012:stack/np-scope-role-123/abc"}'
        ;;
      *"iam get-role"*"--query Role.Arn"*)
        if [ -n "${ROLE_MISSING:-}" ]; then
          echo "An error occurred (NoSuchEntity) when calling the GetRole operation: The role cannot be found." >&2
          return 254
        fi
        echo "arn:aws:iam::123456789012:role/nullplatform/custom-scopes/nullplatform-scopes-123"
        ;;
      *"iam list-attached-role-policies"*)
        echo "arn:aws:iam::123456789012:policy/nullplatform/scope-links/link-1"
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f aws
}

teardown() {
  rm -rf "$OUTPUT_DIR" 2>/dev/null || true
  unset -f aws 2>/dev/null || true
}

stack() {
  jq -cn --arg status "$1" --arg ns "${2:-test-ns}" --arg role "${3:-nullplatform-scopes-123}" '{Stacks: [{
    StackStatus: $status,
    Parameters: [{ParameterKey: "ScopeId", ParameterValue: "123"}, {ParameterKey: "Namespace", ParameterValue: $ns}],
    Outputs: [{OutputKey: "RoleName", OutputValue: $role}, {OutputKey: "RoleArn", OutputValue: ("arn:aws:iam::123456789012:role/nullplatform/custom-scopes/" + $role)}]
  }]}'
}

states() {
  printf '%s\n' "$@" > "$STACK_STATES"
}

@test "role stack: creates the stack from the template, with the service role, the scope id and the namespace" {
  states none "$(stack CREATE_IN_PROGRESS)" "$(stack CREATE_COMPLETE)"

  run bash -c 'source "$CREATE"; echo "ROLE_ARN=$ROLE_ARN"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ IAM role created successfully"
  assert_contains "$output" "ROLE_ARN=arn:aws:iam::123456789012:role/nullplatform/custom-scopes/nullplatform-scopes-123"
  assert_contains "$(cat "$AWS_LOG")" "cloudformation create-stack --stack-name np-scope-role-123 --template-url https://example-bucket.s3.us-east-1.amazonaws.com/scope-role.yaml --role-arn arn:aws:iam::123456789012:role/stack-role --parameters ParameterKey=ScopeId,ParameterValue=123 ParameterKey=Namespace,ParameterValue=test-ns --capabilities CAPABILITY_NAMED_IAM"
}

@test "role stack: makes no IAM call and attaches no policy" {
  states none "$(stack CREATE_COMPLETE)"
  export IAM=$(echo "$IAM" | jq -c '.ROLE = {POLICIES: [{TYPE: "arn", VALUE: "arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"}]}')

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "0"
  [[ "$(cat "$AWS_LOG")" != *"iam "* ]]
}

@test "role stack: reuses a stack that is already complete" {
  states "$(stack CREATE_COMPLETE)"

  run bash -c 'source "$CREATE"; echo "ROLE_ARN=$ROLE_ARN"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ IAM role stack 'np-scope-role-123' already exists for scope 123, reusing it"
  assert_contains "$output" "ROLE_ARN=arn:aws:iam::123456789012:role/nullplatform/custom-scopes/nullplatform-scopes-123"
  [[ "$(cat "$AWS_LOG")" != *"create-stack"* ]]
}

@test "role stack: removes a stack left from a failed attempt and creates it again" {
  states "$(stack ROLLBACK_COMPLETE)" "$(stack DELETE_IN_PROGRESS)" none "$(stack CREATE_COMPLETE)"

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$AWS_LOG")" "cloudformation delete-stack --stack-name np-scope-role-123"
  assert_contains "$(cat "$AWS_LOG")" "cloudformation create-stack --stack-name np-scope-role-123"
}

@test "role stack: a stack another run is creating is waited for" {
  states none "$(stack CREATE_COMPLETE)"
  export CREATE_STACK_ERROR="An error occurred (AlreadyExistsException) when calling the CreateStack operation: Stack [np-scope-role-123] already exists"

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "0"
}

@test "role stack: fails with the reason CloudFormation gave when the stack does not complete" {
  states none "$(stack ROLLBACK_COMPLETE)"

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Stack 'np-scope-role-123' ended as ROLLBACK_COMPLETE: nullplatform-scopes-123 already exists"
}

@test "role stack: fails when the stack cannot be created" {
  states none
  export CREATE_STACK_ERROR="An error occurred (AccessDenied) when calling the CreateStack operation: not authorized"

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Failed to create stack 'np-scope-role-123': An error occurred (AccessDenied)"
  assert_contains "$output" "Check IAM.STACK.TEMPLATE_URL and IAM.STACK.ROLE_ARN against the outputs of the requirements module"
}

@test "role stack: fails when IAM.PREFIX is not the prefix of the template" {
  states "$(stack CREATE_COMPLETE test-ns other-prefix-123)"

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ Stack 'np-scope-role-123' created role 'other-prefix-123', but the service account of the scope is 'nullplatform-scopes-123'"
}

@test "role stack: fails when the role trusts another namespace" {
  states "$(stack CREATE_COMPLETE other-ns)"

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ The role of stack 'np-scope-role-123' trusts namespace 'other-ns', but the scope runs in 'test-ns'"
}

@test "role stack: fails without IAM.STACK.ROLE_ARN" {
  states none
  export IAM=$(echo "$IAM" | jq -c 'del(.STACK.ROLE_ARN)')

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ IAM.STACK.ROLE_ARN is not set"
  [[ ! -f "$AWS_LOG" ]] || [[ "$(cat "$AWS_LOG")" != *"cloudformation"* ]]
}

@test "role stack: fails with IAM.MODE pod_identity" {
  states none
  export IAM=$(echo "$IAM" | jq -c '.MODE = "pod_identity"')

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "1"
  assert_contains "$output" "❌ IAM.STACK cannot be used with IAM.MODE pod_identity"
}

@test "role stack: delete detaches the policies and deletes the stack, not the role" {
  states "$(stack CREATE_COMPLETE)" "$(stack CREATE_COMPLETE)" "$(stack DELETE_IN_PROGRESS)" none

  run bash -c 'source "$DELETE"'

  assert_equal "$status" "0"
  assert_contains "$output" "✅ IAM role stack deleted: np-scope-role-123"
  assert_contains "$(cat "$AWS_LOG")" "iam detach-role-policy --role-name nullplatform-scopes-123 --policy-arn arn:aws:iam::123456789012:policy/nullplatform/scope-links/link-1"
  assert_contains "$(cat "$AWS_LOG")" "cloudformation delete-stack --stack-name np-scope-role-123"
  [[ "$(cat "$AWS_LOG")" != *"iam delete-role "* ]]
}

@test "role stack: delete removes a stack whose role is already gone" {
  export ROLE_MISSING=1
  states "$(stack ROLLBACK_COMPLETE)" none

  run bash -c 'source "$DELETE"'

  assert_equal "$status" "0"
  assert_contains "$(cat "$AWS_LOG")" "cloudformation delete-stack --stack-name np-scope-role-123"
}

@test "role stack: delete with no stack and no role does nothing" {
  export ROLE_MISSING=1
  states none

  run bash -c 'source "$DELETE"'

  assert_equal "$status" "0"
  [[ "$(cat "$AWS_LOG")" != *"delete-stack"* ]]
}

@test "role stack: delete warns and goes on when the stack cannot be deleted" {
  states "$(stack CREATE_COMPLETE)" "$(stack DELETE_FAILED)"

  run bash -c 'source "$DELETE"'

  assert_equal "$status" "0"
  assert_contains "$output" "⚠️  Failed to delete the role stack 'np-scope-role-123'"
}

@test "role stack: the wait for the stack is reported to the trace" {
  states none "$(stack CREATE_IN_PROGRESS)" "$(stack CREATE_IN_PROGRESS)" "$(stack CREATE_COMPLETE)"
  np_scope_wait_heartbeat() { echo "HEARTBEAT $*"; }
  export -f np_scope_wait_heartbeat

  run bash -c 'source "$CREATE"'

  assert_equal "$status" "0"
  assert_contains "$output" "HEARTBEAT role-stack 0 180 CREATE_IN_PROGRESS"
}

@test "role stack: delete leaves a role that no stack created, and says so" {
  states none

  run bash -c 'source "$DELETE"'

  assert_equal "$status" "0"
  assert_contains "$output" "IAM role 'nullplatform-scopes-123' was not created by a role stack, leaving it in place"
  [[ "$(cat "$AWS_LOG")" != *"iam detach-role-policy"* ]]
  [[ "$(cat "$AWS_LOG")" != *"iam delete-role"* ]]
  [[ "$(cat "$AWS_LOG")" != *"cloudformation delete-stack"* ]]
}
