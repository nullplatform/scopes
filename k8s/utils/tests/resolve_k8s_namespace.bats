#!/usr/bin/env bats
# =============================================================================
# Unit tests for resolve_k8s_namespace - the Kubernetes namespace a scope runs
# in: where it already is, if trusted, or the configured value, which may be a
# pattern
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  source "$BATS_TEST_DIRNAME/../resolve_k8s_namespace"

  export KUBECTL_LOG="$(mktemp)"
  export FAILURE_LOG="$(mktemp)"
  export NP_LOG="$(mktemp)"
  unset NAMESPACE_OVERRIDE K8S_NAMESPACE GATEWAY_NAMESPACE TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER
  unset NP_RBAC_CLUSTER_ROLE NP_RBAC_SUBJECT
  export K8S_SERVICE_ACCOUNT_NAMESPACE_FILE="$BATS_TEST_TMPDIR/serviceaccount-namespace"

  # Cluster state the kubectl mock answers from
  export MOCK_SCOPE_NS=""        # namespaces where the scope already has objects, one per line
  export MOCK_LOOKUP_ERROR=""    # error listing the scope's objects
  export MOCK_PODS_NS=""         # namespace of the pods matching a selector
  export MOCK_NAMESPACES=""      # existing namespaces as name=<nullplatform label>, space separated
  export MOCK_NAMESPACE_ERROR="" # error reading a namespace
  export MOCK_ACCESS_NS=""       # namespaces the ServiceAccount already has access to, space separated

  kubectl() {
    echo "$*" >> "$KUBECTL_LOG"
    case "$*" in
      "get deployments,services,cronjobs,jobs -A -l scope_id="*)
        [ -z "$MOCK_LOOKUP_ERROR" ] || { echo "$MOCK_LOOKUP_ERROR" >&2; return 1; }
        printf '%b' "$MOCK_SCOPE_NS" ;;
      "get pods -A -l "*)
        printf '%s' "$MOCK_PODS_NS" ;;
      "get deployments,services,cronjobs,jobs -n "*" -l scope_id="*)
        printf '%b' "$MOCK_SCOPE_NS" ;;
      "auth can-i list secrets -n "*)
        [[ " $MOCK_ACCESS_NS " == *" $6 "* ]] ;;
      "get namespace "*" --ignore-not-found "*)
        [ -z "$MOCK_NAMESPACE_ERROR" ] || { echo "$MOCK_NAMESPACE_ERROR" >&2; return 1; }
        local entry
        for entry in $MOCK_NAMESPACES; do
          [ "${entry%%=*}" = "$3" ] && printf '%s/%s' "$3" "${entry#*=}"
        done
        return 0 ;;
      *)
        echo "unexpected kubectl $*" >&2
        return 1 ;;
    esac
  }
  export -f kubectl

  np_scope_failure() { echo "$1" >> "$FAILURE_LOG"; }
  export -f np_scope_failure

  # nullplatform answers a context build from MOCK_SCOPE_CONTEXT, with the
  # entities of MOCK_SCOPE_ENTITIES when the scope's NRN is given
  export MOCK_SCOPE_CONTEXT='{"scope": {"id": "scope-1", "nrn": "organization=1:account=20:namespace=300:application=4000:scope=scope-1"}, "providers": {}}'
  export MOCK_SCOPE_ENTITIES='{"namespace": {"slug": "payments"}, "account": {"slug": "acme"}}'
  export MOCK_NP_ERROR=""
  np() {
    echo "$*" >> "$NP_LOG"
    [ -z "$MOCK_NP_ERROR" ] || { echo "$MOCK_NP_ERROR" >&2; return 1; }
    if [[ "$*" == *entity_nrn* ]]; then
      echo "$MOCK_SCOPE_CONTEXT" | jq -c --argjson entities "$MOCK_SCOPE_ENTITIES" '. + $entities'
    else
      echo "$MOCK_SCOPE_CONTEXT"
    fi
  }
  export -f np

  export CONTEXT='{
    "scope": {"id": "scope-1", "dimensions": {"environment": "production"}},
    "namespace": {"id": 300, "slug": "payments"},
    "account": {"id": 20, "slug": "acme"}
  }'
}

teardown() {
  rm -f "$KUBECTL_LOG" "$FAILURE_LOG" "$NP_LOG"
  unset -f kubectl log np_scope_failure np
}

assert_no_namespace_read() {
  [ -z "$(grep -F "get namespace " "$KUBECTL_LOG")" ]
}

# Permissions only in namespaces labeled nullplatform=true (agent chart, scope: labeled)
labeled_access() {
  export NP_RBAC_CLUSTER_ROLE=scopes-role NP_RBAC_SUBJECT=agents:worker
}

assert_no_cluster_wide_read() {
  [ -z "$(grep -F -- " -A " "$KUBECTL_LOG")" ]
}

# =============================================================================
# A plain namespace: behaviour is unchanged
# =============================================================================
@test "resolve_k8s_namespace: a new scope uses a plain configured namespace as is" {
  resolve_k8s_namespace "nullplatform"

  assert_equal "$K8S_NAMESPACE" "nullplatform"
}

@test "resolve_k8s_namespace: without a scope id it never calls kubectl" {
  CONTEXT=$(echo "$CONTEXT" | jq 'del(.scope.id)')

  resolve_k8s_namespace "nullplatform"

  assert_equal "$K8S_NAMESPACE" "nullplatform"
  assert_equal "$(cat "$KUBECTL_LOG")" ""
}

@test "resolve_k8s_namespace: a fixed configured namespace is never checked, default included" {
  resolve_k8s_namespace "default"

  assert_equal "$K8S_NAMESPACE" "default"
  assert_no_namespace_read
}

# =============================================================================
# Existing scopes stay in a trusted namespace
# =============================================================================
@test "resolve_k8s_namespace: an existing scope stays in a labeled namespace when the configured namespace changes" {
  export MOCK_SCOPE_NS="old-namespace"
  export MOCK_NAMESPACES="old-namespace=true"

  resolve_k8s_namespace "nullplatform"

  assert_equal "$K8S_NAMESPACE" "old-namespace"
}

@test "resolve_k8s_namespace: an existing scope in the configured namespace needs no label" {
  export MOCK_SCOPE_NS="apps"

  resolve_k8s_namespace "apps"

  assert_equal "$K8S_NAMESPACE" "apps"
  assert_no_namespace_read
}

@test "resolve_k8s_namespace: a legacy scope in an unlabeled nullplatform namespace stays there when a pattern is configured" {
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].cluster.namespace = "{.namespace.slug}"')
  export K8S_NAMESPACE="{.namespace.slug}"
  export MOCK_SCOPE_NS="nullplatform"
  export MOCK_NAMESPACES="nullplatform="

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "nullplatform"
  assert_no_namespace_read
}

@test "resolve_k8s_namespace: the configured namespace is also read from scope-configurations, as build_context reads it" {
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].cluster.namespace = "apps"')
  export MOCK_SCOPE_NS="apps"

  # some callers pass a narrower value
  resolve_k8s_namespace "nullplatform"

  assert_equal "$K8S_NAMESPACE" "apps"
  assert_no_namespace_read
}

@test "resolve_k8s_namespace: a scope in the container-orchestration namespace stays there when scope-configurations names another one" {
  CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["container-orchestration"].cluster.namespace = "apps"
    | .providers["scope-configurations"].cluster.namespace = "team-a"')
  export MOCK_SCOPE_NS="apps"
  export MOCK_NAMESPACES="apps="

  # day-2 actions pass the value k8s_configured_namespace picks
  resolve_k8s_namespace "team-a"

  assert_equal "$K8S_NAMESPACE" "apps"
  assert_no_namespace_read
}

@test "resolve_k8s_namespace: a pattern in the configuration trusts no namespace by name" {
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].cluster.namespace = "{.namespace.slug}"')
  export MOCK_SCOPE_NS="payments"
  export MOCK_NAMESPACES="payments="

  run resolve_k8s_namespace "apps"

  [ "$status" -eq 1 ]
  assert_contains "$output" "has objects only in namespaces not managed by nullplatform: payments"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceNotManaged"
}

@test "resolve_k8s_namespace: the configured namespace is also read from NAMESPACE_OVERRIDE and K8S_NAMESPACE" {
  export MOCK_SCOPE_NS="apps"
  local variable
  for variable in NAMESPACE_OVERRIDE K8S_NAMESPACE; do
    unset NAMESPACE_OVERRIDE K8S_NAMESPACE
    export "$variable=apps"

    resolve_k8s_namespace "nullplatform"

    assert_equal "$K8S_NAMESPACE" "apps"
  done
  assert_no_namespace_read
}

@test "resolve_k8s_namespace: a scope left in default by an old fixed namespace stays there once default is labeled" {
  export MOCK_SCOPE_NS="default"
  export MOCK_NAMESPACES="default=true"

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "default"
}

@test "resolve_k8s_namespace: an existing scope in a configured reserved namespace stays there" {
  export MOCK_SCOPE_NS="default"

  resolve_k8s_namespace "default"

  assert_equal "$K8S_NAMESPACE" "default"
}

@test "resolve_k8s_namespace: looks the scope up by the context scope id" {
  resolve_k8s_namespace "nullplatform"

  assert_contains "$(cat "$KUBECTL_LOG")" "get deployments,services,cronjobs,jobs -A -l scope_id=scope-1"
}

@test "resolve_k8s_namespace: an explicit scope id wins over the context" {
  resolve_k8s_namespace "nullplatform" "scope-from-tags"

  assert_contains "$(cat "$KUBECTL_LOG")" "scope_id=scope-from-tags"
}

@test "resolve_k8s_namespace: falls back to the scope id in the context tags" {
  CONTEXT=$(echo "$CONTEXT" | jq 'del(.scope.id) | .tags.scope_id = "scope-2"')

  resolve_k8s_namespace "nullplatform"

  assert_contains "$(cat "$KUBECTL_LOG")" "scope_id=scope-2"
}

# =============================================================================
# Labels are not proof: anyone who can create an object can set them
# =============================================================================
@test "resolve_k8s_namespace: ignores the scope's labels in an untrusted namespace when a trusted one has its objects" {
  export MOCK_SCOPE_NS="nullplatform\nattacker\n"
  export MOCK_NAMESPACES="attacker="

  resolve_k8s_namespace "nullplatform" > "$BATS_TEST_TMPDIR/output"

  assert_equal "$K8S_NAMESPACE" "nullplatform"
  assert_contains "$(cat "$BATS_TEST_TMPDIR/output")" "Ignoring objects labeled scope_id=scope-1 in namespaces not managed by nullplatform: attacker"
}

@test "resolve_k8s_namespace: fails when the scope's objects are in more than one trusted namespace" {
  export MOCK_SCOPE_NS="nullplatform\nattacker\n"
  export MOCK_NAMESPACES="attacker=true"

  run resolve_k8s_namespace "nullplatform"

  [ "$status" -eq 1 ]
  assert_contains "$output" "has objects in more than one namespace: attacker nullplatform"
  assert_equal "$(cat "$FAILURE_LOG")" "ScopeInSeveralNamespaces"
}

@test "resolve_k8s_namespace: refuses a scope whose objects are only in untrusted namespaces" {
  export MOCK_SCOPE_NS="old-namespace"
  export MOCK_NAMESPACES="old-namespace="

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "has objects only in namespaces not managed by nullplatform: old-namespace"
  assert_contains "$output" "kubectl label namespace <namespace> nullplatform=true"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceNotManaged"
}

@test "resolve_k8s_namespace: fails when a namespace with the scope's objects cannot be read" {
  export MOCK_SCOPE_NS="old-namespace"
  export MOCK_NAMESPACE_ERROR="the server is currently unable to handle the request"

  run resolve_k8s_namespace "nullplatform"

  [ "$status" -eq 1 ]
  assert_contains "$output" "Could not read namespace 'old-namespace': the server is currently unable to handle the request"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceUnreadable"
}

# =============================================================================
# The scope's objects cannot be listed
# =============================================================================
@test "resolve_k8s_namespace: with a fixed namespace, a failed lookup uses it and warns" {
  export MOCK_LOOKUP_ERROR="deployments.apps is forbidden"

  resolve_k8s_namespace "nullplatform" > "$BATS_TEST_TMPDIR/output"

  assert_equal "$K8S_NAMESPACE" "nullplatform"
  assert_contains "$(cat "$BATS_TEST_TMPDIR/output")" "using 'nullplatform': deployments.apps is forbidden"
}

@test "resolve_k8s_namespace: with a pattern, a failed lookup fails instead of rendering a new namespace" {
  export MOCK_LOOKUP_ERROR="deployments.apps is forbidden"

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "Could not look up the namespace scope scope-1 runs in: deployments.apps is forbidden"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceLookupFailed"
}

# =============================================================================
# A pattern: one Kubernetes namespace per nullplatform namespace, or any other
# grouping the context allows
# =============================================================================
@test "resolve_k8s_namespace: {.namespace.slug} gives a new scope the nullplatform namespace slug" {
  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "payments"
}

@test "resolve_k8s_namespace: the pattern can prefix the account slug" {
  resolve_k8s_namespace "{.account.slug}-{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "acme-payments"
}

@test "resolve_k8s_namespace: the pattern can read scope dimensions" {
  resolve_k8s_namespace "{.namespace.slug}-{.scope.dimensions.environment}"

  assert_equal "$K8S_NAMESPACE" "payments-production"
}

@test "resolve_k8s_namespace: the pattern can carry fixed text" {
  resolve_k8s_namespace "apps-{.namespace.slug}-{.scope.dimensions.environment}-team"

  assert_equal "$K8S_NAMESPACE" "apps-payments-production-team"
}

@test "resolve_k8s_namespace: the pattern can read context tags" {
  CONTEXT=$(echo "$CONTEXT" | jq 'del(.namespace) | .tags = {namespace: "billing"}')

  resolve_k8s_namespace "{.tags.namespace}"

  assert_equal "$K8S_NAMESPACE" "billing"
}

@test "resolve_k8s_namespace: a rendered name longer than 63 characters is cut to 63" {
  CONTEXT=$(echo "$CONTEXT" | jq --arg slug "$(printf 'a%.0s' {1..70})" '.namespace.slug = $slug')

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "${#K8S_NAMESPACE}" "63"
}

@test "resolve_k8s_namespace: a rendered namespace that exists with nullplatform=true is reused" {
  export MOCK_NAMESPACES="payments=true"

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "payments"
}

@test "resolve_k8s_namespace: rejects a rendered namespace that exists without nullplatform=true" {
  export MOCK_NAMESPACES="payments="

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "renders 'payments', an existing namespace not managed by nullplatform"
  assert_contains "$output" "kubectl label namespace payments nullplatform=true"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceNotManaged"
}

@test "resolve_k8s_namespace: fails when the rendered namespace cannot be read" {
  export MOCK_NAMESPACE_ERROR="namespaces \"payments\" is forbidden"

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "Could not read namespace 'payments': namespaces \"payments\" is forbidden"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceUnreadable"
}

@test "resolve_k8s_namespace: rejects reserved namespaces" {
  local slug
  for slug in default kube-system kube-public gateways; do
    CONTEXT=$(echo "$CONTEXT" | jq --arg slug "$slug" '.namespace.slug = $slug')
    : > "$FAILURE_LOG"

    run resolve_k8s_namespace "{.namespace.slug}"

    [ "$status" -eq 1 ]
    assert_contains "$output" "renders '$slug', a namespace reserved"
    assert_equal "$(cat "$FAILURE_LOG")" "NamespaceReserved"
  done
}

@test "resolve_k8s_namespace: rejects the configured gateway namespace, from a provider or GATEWAY_NAMESPACE" {
  CONTEXT=$(echo "$CONTEXT" | jq '.namespace.slug = "istio-gw" | .providers["scope-configurations"].networking.gateway_namespace = "istio-gw"')

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceReserved"

  CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers)')
  export GATEWAY_NAMESPACE="istio-gw"

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "renders 'istio-gw', a namespace reserved"
}

@test "resolve_k8s_namespace: rejects the namespaces of public and private additional gateways" {
  CONTEXT=$(echo "$CONTEXT" | jq '.namespace.slug = "edge-gw" | .providers["scope-configurations"].networking.additional_public_gateways = [{"name": "edge", "namespace": "edge-gw"}]')

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceReserved"

  : > "$FAILURE_LOG"
  CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers) | .providers["container-orchestration"].gateway.additional_private_gateways = [{"name": "edge", "namespace": "edge-gw"}]')

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceReserved"
}

@test "resolve_k8s_namespace: an invalid additional gateways list reserves nothing extra" {
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.additional_public_gateways = "not-a-list"')

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "payments"
}

@test "resolve_k8s_namespace: rejects the agent's namespace" {
  echo "np-agent" > "$K8S_SERVICE_ACCOUNT_NAMESPACE_FILE"
  CONTEXT=$(echo "$CONTEXT" | jq '.namespace.slug = "np-agent"')

  run resolve_k8s_namespace "{.namespace.slug}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "renders 'np-agent', a namespace reserved"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceReserved"
}

@test "resolve_k8s_namespace: outside the agent pod, without a service account file, the agent's namespace is unknown" {
  CONTEXT=$(echo "$CONTEXT" | jq '.namespace.slug = "np-agent"')

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "np-agent"
}

@test "resolve_k8s_namespace: rejects a pattern the naming engine rejects" {
  run resolve_k8s_namespace "{.namespace.slug}_{.account.slug}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "Could not render the Kubernetes namespace from pattern"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespacePatternInvalid"
}

@test "resolve_k8s_namespace: rejects a placeholder that is an object, not a single value" {
  run resolve_k8s_namespace "{.namespace.slug}-{.scope.dimensions}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "which is not a valid Kubernetes namespace name"
  assert_contains "$output" "{.scope.dimensions.environment}"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespacePatternInvalid"
}

@test "resolve_k8s_namespace: rejects a rendered name that is not a valid namespace name" {
  run resolve_k8s_namespace "{.namespace.slug}-"

  [ "$status" -eq 1 ]
  assert_contains "$output" "renders 'payments-', which is not a valid Kubernetes namespace name"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespacePatternInvalid"
}

@test "resolve_k8s_namespace: fails when the pattern reads a field the context lacks" {
  run resolve_k8s_namespace "{.namespace.slug}-{.scope.dimensions.region}"

  [ "$status" -eq 1 ]
  assert_contains "$output" "resolves to an empty value"
}

# =============================================================================
# Read actions
# =============================================================================
@test "k8s_namespace_of_pods: returns the namespace of the matching pods" {
  export MOCK_PODS_NS="payments"

  assert_equal "$(k8s_namespace_of_pods "application_id=4000")" "payments"
}

# =============================================================================
# k8s_scope_runs_here
# =============================================================================
@test "k8s_scope_runs_here: off by default, it never calls kubectl" {
  unset TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER
  run k8s_scope_runs_here "scope-1"
  [ "$status" -eq 0 ]
  [ ! -s "$KUBECTL_LOG" ]
}

@test "k8s_scope_runs_here: succeeds when the cluster has objects of the scope" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_SCOPE_NS="payments\n"
  run k8s_scope_runs_here "scope-1"
  [ "$status" -eq 0 ]
  grep -qF "get deployments,services,cronjobs,jobs -A -l scope_id=scope-1" "$KUBECTL_LOG"
}

@test "k8s_scope_runs_here: fails when the cluster has no object of the scope" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  run k8s_scope_runs_here "scope-1"
  [ "$status" -eq 1 ]
  assert_contains "$output" "scope scope-1 has no deployments, services, cronjobs or jobs in this cluster"
}

@test "k8s_scope_runs_here: succeeds when the lookup fails, as it cannot tell" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_LOOKUP_ERROR="forbidden"
  run k8s_scope_runs_here "scope-1"
  [ "$status" -eq 0 ]
  assert_contains "$output" "could not check whether scope scope-1 runs in this cluster"
}

@test "k8s_scope_runs_here: without a scope id it never calls kubectl" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  run k8s_scope_runs_here ""
  [ "$status" -eq 0 ]
  [ ! -s "$KUBECTL_LOG" ]
}

@test "k8s_scope_runs_here: with permissions only in labeled namespaces, looks in the scope's namespace" {
  labeled_access
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true K8S_NAMESPACE="team-a"
  export MOCK_ACCESS_NS="team-a" MOCK_SCOPE_NS="team-a\n"

  k8s_scope_runs_here "scope-1"

  grep -qF "get deployments,services,cronjobs,jobs -n team-a -l scope_id=scope-1" "$KUBECTL_LOG"
  assert_no_cluster_wide_read
}

@test "k8s_scope_runs_here: with permissions only in labeled namespaces, fails when the scope's namespace holds none of its objects" {
  labeled_access
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true K8S_NAMESPACE="team-a"
  export MOCK_ACCESS_NS="team-a"

  run k8s_scope_runs_here "scope-1"

  [ "$status" -eq 1 ]
  assert_contains "$output" "scope scope-1 has no deployments, services, cronjobs or jobs in this cluster"
}

@test "k8s_scope_runs_here: with permissions only in labeled namespaces, succeeds when the namespace cannot be resolved" {
  labeled_access
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true MOCK_NP_ERROR="unauthorized"

  run k8s_scope_runs_here "scope-1"

  [ "$status" -eq 0 ]
  assert_contains "$output" "could not check whether scope scope-1 runs in this cluster"
}

# =============================================================================
# Permissions only in labeled namespaces: no lookup across namespaces
# =============================================================================
@test "resolve_k8s_namespace: with permissions only in labeled namespaces, uses the configured namespace without looking the scope up" {
  labeled_access
  export MOCK_SCOPE_NS="legacy\n" MOCK_ACCESS_NS="nullplatform"

  resolve_k8s_namespace "nullplatform"

  assert_equal "$K8S_NAMESPACE" "nullplatform"
  assert_no_cluster_wide_read
}

@test "resolve_k8s_namespace: with permissions only in labeled namespaces, renders the pattern without looking the scope up" {
  labeled_access
  export MOCK_SCOPE_NS="legacy\n" MOCK_NAMESPACES="payments=true" MOCK_ACCESS_NS="payments"

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "payments"
  assert_equal "$K8S_NAMESPACE_RENDERED" "true"
  assert_no_cluster_wide_read
}

@test "resolve_k8s_namespace: with permissions only in labeled namespaces, fails for a configured namespace without the label" {
  labeled_access
  export MOCK_NAMESPACES="apps="

  run resolve_k8s_namespace "apps"

  [ "$status" -eq 1 ]
  assert_contains "$output" "Namespace 'apps' is not managed by nullplatform"
  assert_equal "$(cat "$FAILURE_LOG")" "NamespaceNotManaged"
}

@test "resolve_k8s_namespace: with permissions only in labeled namespaces, a namespace that does not exist yet is resolved" {
  labeled_access

  resolve_k8s_namespace "{.namespace.slug}"

  assert_equal "$K8S_NAMESPACE" "payments"
}

# =============================================================================
# k8s_read_namespace
# =============================================================================
@test "k8s_read_namespace: returns the namespace of the matching pods" {
  export MOCK_PODS_NS="payments"

  k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  assert_equal "$K8S_READ_NAMESPACE" "payments"
  [ ! -s "$NP_LOG" ]
}

@test "k8s_read_namespace: falls back to the default when no pod matches" {
  k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  assert_equal "$K8S_READ_NAMESPACE" "nullplatform"
}

@test "k8s_read_namespace: with permissions only in labeled namespaces, resolves a fixed namespace from the scope's providers" {
  labeled_access
  export MOCK_ACCESS_NS="team-a" MOCK_PODS_NS="elsewhere"
  export MOCK_SCOPE_CONTEXT=$(echo "$MOCK_SCOPE_CONTEXT" | jq -c '.providers["container-orchestration"].cluster.namespace = "team-a"')
  export CONTEXT='{"arguments": {"scope_id": "scope-1"}}'

  k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  assert_equal "$K8S_READ_NAMESPACE" "team-a"
  assert_equal "$(wc -l < "$NP_LOG" | tr -d ' ')" "1"
  assert_contains "$(cat "$NP_LOG")" '--notification {"parameters":{"scope_id":"scope-1"}} --include scope,providers --provider-categories container-orchestration,scope-configurations'
  assert_no_cluster_wide_read
  assert_equal "$CONTEXT" '{"arguments": {"scope_id": "scope-1"}}'
}

@test "k8s_read_namespace: with permissions only in labeled namespaces, reads the entities a namespace pattern names" {
  labeled_access
  export MOCK_ACCESS_NS="payments" MOCK_NAMESPACES="payments=true"
  export MOCK_SCOPE_CONTEXT=$(echo "$MOCK_SCOPE_CONTEXT" | jq -c '.providers["container-orchestration"].cluster.namespace = "{.namespace.slug}"')

  k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  assert_equal "$K8S_READ_NAMESPACE" "payments"
  assert_equal "$(wc -l < "$NP_LOG" | tr -d ' ')" "2"
  assert_contains "$(tail -1 "$NP_LOG")" '--notification {"entity_nrn":"organization=1:account=20:namespace=300:application=4000:scope=scope-1"} --include scope,application,namespace,account,providers'
}

@test "k8s_read_namespace: with permissions only in labeled namespaces, the operator's namespace is used when no provider sets one" {
  labeled_access
  export K8S_NAMESPACE="team-b" MOCK_ACCESS_NS="team-b"

  k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  assert_equal "$K8S_READ_NAMESPACE" "team-b"
  assert_equal "$K8S_NAMESPACE" "team-b"
}

@test "k8s_read_namespace: with permissions only in labeled namespaces, reads nullplatform once per scope" {
  labeled_access
  export MOCK_ACCESS_NS="nullplatform"

  k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"
  k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  assert_equal "$K8S_READ_NAMESPACE" "nullplatform"
  assert_equal "$(wc -l < "$NP_LOG" | tr -d ' ')" "1"
}

@test "k8s_read_namespace: with permissions only in labeled namespaces, fails when the scope cannot be read" {
  labeled_access
  export MOCK_NP_ERROR="unauthorized"

  run k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  [ "$status" -eq 1 ]
  assert_contains "$output" "Could not read scope scope-1 from nullplatform to resolve its namespace"
}

@test "k8s_read_namespace: with permissions only in labeled namespaces, fails when the scope's namespace lacks the label" {
  labeled_access
  export MOCK_NAMESPACES="team-a="
  export MOCK_SCOPE_CONTEXT=$(echo "$MOCK_SCOPE_CONTEXT" | jq -c '.providers["container-orchestration"].cluster.namespace = "team-a"')

  run k8s_read_namespace "scope-1" "scope_id=scope-1" "nullplatform"

  [ "$status" -eq 1 ]
  assert_contains "$output" "Namespace 'team-a' is not managed by nullplatform"
}

@test "k8s_read_namespace: with permissions only in labeled namespaces, uses the default without a scope id" {
  labeled_access
  export MOCK_ACCESS_NS="nullplatform"

  k8s_read_namespace "null" "application_id=4000" "nullplatform"

  assert_equal "$K8S_READ_NAMESPACE" "nullplatform"
  [ ! -s "$NP_LOG" ]
  grep -qF "auth can-i list secrets -n nullplatform" "$KUBECTL_LOG"
}
