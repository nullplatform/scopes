#!/usr/bin/env bats
# =============================================================================
# Unit tests for ensure_asset_name
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { echo "[$1] $2"; }
  np_scope_output() { echo "output $1=$2"; }
  export -f log np_scope_output

  export SCRIPT="$PROJECT_ROOT/k8s/scope/ensure_asset_name"
  export SCOPE_ID="42"
  export NP_CALLS="$BATS_TEST_TMPDIR/np_calls"
  : >"$NP_CALLS"

  export CONTEXT='{"scope":{"id":42}}'
  # What np scope read returns, and how np scope patch answers.
  export STUB_SCOPE='{"id":42,"asset_name":null}'
  export STUB_READ_RC=0
  export STUB_PATCH='{}'
  export STUB_PATCH_RC=0

  np() {
    echo "np $*" >>"$NP_CALLS"
    case "$1 $2" in
      "scope read") echo "$STUB_SCOPE"; return "$STUB_READ_RC" ;;
      "scope patch") echo "$STUB_PATCH"; return "$STUB_PATCH_RC" ;;
    esac
  }
  export -f np
}

refute_contains() {
  if [[ "$1" == *"$2"* ]]; then
    echo "Expected not to contain: $2" >&2
    echo "Actual: $1" >&2
    return 1
  fi
}

run_script() {
  run bash -c 'source "$SCRIPT"; echo "context=$CONTEXT"'
}

@test "ensure_asset_name: sets main on a scope without asset name" {
  run_script

  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_CALLS")" 'np scope patch --id 42 --body {"asset_name":"main"} --format json'
  assert_contains "$output" "✅ Scope asset name set to 'main'"
  assert_contains "$output" 'output asset_name="main"'
  assert_contains "$output" '"asset_name": "main"'
}

@test "ensure_asset_name: uses DEFAULT_ASSET_NAME" {
  export DEFAULT_ASSET_NAME="api"

  run_script

  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_CALLS")" '{"asset_name":"api"}'
}

@test "ensure_asset_name: keeps the asset name from the context, without API calls" {
  export CONTEXT='{"scope":{"id":42,"asset_name":"worker"}}'

  run_script

  assert_equal "$status" "0"
  assert_equal "$(cat "$NP_CALLS")" ""
  assert_contains "$output" "already has asset name 'worker'"
}

@test "ensure_asset_name: keeps the asset name the scope already has" {
  export STUB_SCOPE='{"id":42,"asset_name":"worker"}'

  run_script

  assert_equal "$status" "0"
  assert_contains "$(cat "$NP_CALLS")" "np scope read --id 42"
  refute_contains "$(cat "$NP_CALLS")" "scope patch"
}

@test "ensure_asset_name: warns and succeeds when the scope cannot be read" {
  export STUB_SCOPE='forbidden'
  export STUB_READ_RC=1

  run_script

  assert_equal "$status" "0"
  refute_contains "$(cat "$NP_CALLS")" "scope patch"
  assert_contains "$output" "[warn] ⚠️  Could not read scope 42"
}

@test "ensure_asset_name: warns and succeeds when the patch fails" {
  export STUB_PATCH='forbidden'
  export STUB_PATCH_RC=1

  run_script

  assert_equal "$status" "0"
  assert_contains "$output" "[warn] ⚠️  Could not set asset name 'main' on scope 42"
  assert_contains "$output" "np scope patch --id 42 --body '{\"asset_name\":\"main\"}'"
  refute_contains "$output" "✅"
}

@test "ensure_asset_name: treats an API error printed with exit 0 as a failure" {
  export STUB_PATCH='{"code":"forbidden","message":"not allowed"}'

  run_script

  assert_equal "$status" "0"
  assert_contains "$output" "[warn] ⚠️  Could not set asset name 'main' on scope 42"
  refute_contains "$output" "✅"
}
