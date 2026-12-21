#!/usr/bin/env bats
# =============================================================================
# Unit tests for resolve_iam_config - the IAM settings of a scope: $IAM as it
# is, or built from the scope-configurations provider
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  source "$BATS_TEST_DIRNAME/../get_config_value"
  source "$BATS_TEST_DIRNAME/../resolve_iam_config"

  unset IAM
  export CONTEXT='{"providers":{}}'
}

@test "resolve_iam_config: IAM from the environment is kept as it is" {
  export IAM='{"ENABLED":true,"PREFIX":"from-env"}'
  export CONTEXT='{"providers":{"scope-configurations":{"security":{"iam_enabled":false,"iam_prefix":"from-provider"}}}}'

  resolve_iam_config

  assert_equal "$IAM" '{"ENABLED":true,"PREFIX":"from-env"}'
}

@test "resolve_iam_config: without IAM and without a provider, IAM is off" {
  resolve_iam_config

  assert_equal "$(echo "$IAM" | jq -c .)" '{"ENABLED":false,"ROLE":{"POLICIES":[]}}'
}

@test "resolve_iam_config: without IAM, the settings come from the scope-configurations provider" {
  export CONTEXT='{"providers":{"scope-configurations":{"security":{
    "iam_enabled": true,
    "iam_prefix": "nullplatform-scopes",
    "iam_boundary_arn": "arn:aws:iam::123456789012:policy/boundary",
    "iam_policies": [{"TYPE":"arn","VALUE":"arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"}]
  }}}}'

  resolve_iam_config

  assert_equal "$(echo "$IAM" | jq -c .)" '{"ENABLED":true,"PREFIX":"nullplatform-scopes","ROLE":{"POLICIES":[{"TYPE":"arn","VALUE":"arn:aws:iam::aws:policy/AmazonS3ReadOnlyAccess"}],"BOUNDARY_ARN":"arn:aws:iam::123456789012:policy/boundary"}}'
}

@test "resolve_iam_config: exports IAM for the next steps" {
  export CONTEXT='{"providers":{"scope-configurations":{"security":{"iam_enabled":true,"iam_prefix":"p"}}}}'

  resolve_iam_config

  assert_equal "$(bash -c 'echo "$IAM" | jq -r .PREFIX')" "p"
}
