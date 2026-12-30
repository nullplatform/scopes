#!/usr/bin/env bats
# =============================================================================
# Tests that verify ocp workflows override the base k8s steps that do not apply
# to OpenShift: DNS records and the Ingress diagnostics.
#
# Contract:
#   - Overlay must mark the DNS step with `action: skip`.
#   - Base workflow must still declare the step under the same name, otherwise
#     a rename upstream would silently re-enable the step here.
#   - Diagnose must run every folder of the base workflow but networking.
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  export OVERLAY="$PROJECT_ROOT/ocp"
  export BASE="$PROJECT_ROOT/k8s"
}

diagnose_folders() {
  grep -F '$SERVICE_PATH/diagnose/' "$1" | grep -E '^ +- "' | tr -d ' "-'
}

# =============================================================================
# dns
# =============================================================================
@test "base k8s workflows declare the DNS steps" {
  for action in create delete; do
    run grep -A 2 "name: $action dns" "$BASE/scope/workflows/$action.yaml"

    assert_equal "$status" "0"
    assert_contains "$output" "networking/dns/manage_dns"
  done

  # update takes its DNS step from create.
  run grep -F '$SERVICE_PATH/scope/workflows/create.yaml' "$BASE/scope/workflows/update.yaml"
  assert_equal "$status" "0"
}

@test "ocp overlays skip the DNS steps" {
  for step in create:create update:create delete:delete; do
    run grep -A 1 "name: ${step#*:} dns" "$OVERLAY/scope/workflows/${step%:*}.yaml"

    assert_equal "$status" "0"
    assert_contains "$output" "action: skip"
  done
}

# =============================================================================
# diagnose
# =============================================================================
@test "ocp diagnose overlays run every base folder except networking" {
  for entity in scope deployment; do
    expected="$(diagnose_folders "$BASE/$entity/workflows/diagnose.yaml" | grep -v '/networking$')"

    [ -n "$expected" ]
    assert_equal "$(diagnose_folders "$OVERLAY/$entity/workflows/diagnose.yaml")" "$expected"
  done
}
