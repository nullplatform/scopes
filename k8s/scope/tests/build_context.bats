#!/usr/bin/env bats
# =============================================================================
# Unit tests for build_context
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log
  source "$PROJECT_ROOT/k8s/utils/get_config_value"

  export SCRIPT="$PROJECT_ROOT/k8s/scope/build_context"

  # Mock kubectl - namespace exists by default
  kubectl() {
    case "$1" in
      get)
        if [ "$2" = "namespace" ]; then
          return 0
        fi
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  # Create temp output directory
  export NP_OUTPUT_DIR="$(mktemp -d)"
  export SERVICE_PATH="$PROJECT_ROOT/k8s"

  # Default values from values.yaml
  export K8S_NAMESPACE="nullplatform"
  export USE_ACCOUNT_SLUG="false"
  export PUBLIC_GATEWAY_NAME="gateway-public"
  export PRIVATE_GATEWAY_NAME="gateway-internal"
  export K8S_MODIFIERS="{}"

  # Base CONTEXT with required fields
  export CONTEXT='{
    "scope": {
      "id": "test-scope-123",
      "slug": "test-scope",
      "nrn": "nrn:organization=100:account=200:namespace=300:application=400",
      "domain": "test.nullapps.io",
      "capabilities": {
        "visibility": "public"
      }
    },
    "namespace": {
      "slug": "test-namespace"
    },
    "application": {
      "slug": "test-app"
    },
    "providers": {
      "cloud-providers": {
        "account": {
          "region": "us-east-1"
        },
        "networking": {
          "domain_name": "cloud-domain.io",
          "application_domain": "false"
        }
      },
      "container-orchestration": {
        "cluster": {
          "namespace": "default-namespace"
        },
        "gateway": {
          "public_name": "co-gateway-public",
          "private_name": "co-gateway-private"
        },
        "balancer": {
          "public_name": "co-balancer-public",
          "private_name": "co-balancer-private"
        }
      }
    }
  }'
}

teardown() {
  rm -rf "$NP_OUTPUT_DIR"
  unset NAMESPACE_OVERRIDE
  unset K8S_MODIFIERS
  unset -f kubectl
}

# =============================================================================
# Success flow - logging
# =============================================================================
@test "build_context: success flow - displays all messages" {
  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Validating namespace 'default-namespace' exists..."
  assert_contains "$output" "✅ Namespace 'default-namespace' exists"
  assert_contains "$output" "📋 Scope: test-scope-123 | Visibility: public | Domain: test.nullapps.io"
  assert_contains "$output" "📋 Namespace: default-namespace | Region: us-east-1 | Gateway: co-gateway-public | ALB: co-balancer-public"
  assert_contains "$output" "📋 Gateways: gateways/co-gateway-public"
  assert_contains "$output" "✅ Scope context built successfully"
}

# =============================================================================
# Full CONTEXT validation (public visibility)
# =============================================================================
@test "build_context: produces complete CONTEXT with all expected fields (public)" {
  source "$SCRIPT"

  local expected_json='{
    "scope": {
      "id": "test-scope-123",
      "slug": "test-scope",
      "nrn": "nrn:organization=100:account=200:namespace=300:application=400",
      "domain": "test.nullapps.io",
      "capabilities": {
        "visibility": "public"
      }
    },
    "namespace": {
      "slug": "test-namespace"
    },
    "application": {
      "slug": "test-app"
    },
    "providers": {
      "cloud-providers": {
        "account": {
          "region": "us-east-1"
        },
        "networking": {
          "domain_name": "cloud-domain.io",
          "application_domain": "false"
        }
      },
      "container-orchestration": {
        "cluster": {
          "namespace": "default-namespace"
        },
        "gateway": {
          "public_name": "co-gateway-public",
          "private_name": "co-gateway-private"
        },
        "balancer": {
          "public_name": "co-balancer-public",
          "private_name": "co-balancer-private"
        }
      }
    },
    "ingress_visibility": "internet-facing",
    "k8s_namespace": "default-namespace",
    "region": "us-east-1",
    "gateway_name": "co-gateway-public",
    "gateway_namespace": "gateways",
    "gateways": [{"name": "co-gateway-public", "namespace": "gateways"}],
    "alb_name": "co-balancer-public",
    "component": "test-namespace-test-app",
    "base_domain": "cloud-domain.io",
    "k8s_modifiers": {},
    "names": {
      "deployment": "",
      "service": "",
      "hpa": "",
      "pdb": "",
      "secret": "",
      "secret_files": "",
      "cronjob": "",
      "scope_ingress": "k-8-s-test-scope-test-scope-123-internet-facing",
      "scope_dns": "k8s-test-app-test-scope-test-scope-123-dns",
      "serving_cert": "d-test-scope-123",
      "blue_deployment": "",
      "blue_service": ""
    }
  }'

  assert_json_equal "$CONTEXT" "$expected_json" "Complete CONTEXT (public)"
}

# =============================================================================
# Full CONTEXT validation (private visibility)
# =============================================================================
@test "build_context: produces complete CONTEXT with all expected fields (private)" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.scope.capabilities.visibility = "private"')

  source "$SCRIPT"

  local expected_json='{
    "scope": {
      "id": "test-scope-123",
      "slug": "test-scope",
      "nrn": "nrn:organization=100:account=200:namespace=300:application=400",
      "domain": "test.nullapps.io",
      "capabilities": {
        "visibility": "private"
      }
    },
    "namespace": {
      "slug": "test-namespace"
    },
    "application": {
      "slug": "test-app"
    },
    "providers": {
      "cloud-providers": {
        "account": {
          "region": "us-east-1"
        },
        "networking": {
          "domain_name": "cloud-domain.io",
          "application_domain": "false"
        }
      },
      "container-orchestration": {
        "cluster": {
          "namespace": "default-namespace"
        },
        "gateway": {
          "public_name": "co-gateway-public",
          "private_name": "co-gateway-private"
        },
        "balancer": {
          "public_name": "co-balancer-public",
          "private_name": "co-balancer-private"
        }
      }
    },
    "ingress_visibility": "internal",
    "k8s_namespace": "default-namespace",
    "region": "us-east-1",
    "gateway_name": "co-gateway-private",
    "gateway_namespace": "gateways",
    "gateways": [{"name": "co-gateway-private", "namespace": "gateways"}],
    "alb_name": "co-balancer-private",
    "component": "test-namespace-test-app",
    "base_domain": "cloud-domain.io",
    "k8s_modifiers": {},
    "names": {
      "deployment": "",
      "service": "",
      "hpa": "",
      "pdb": "",
      "secret": "",
      "secret_files": "",
      "cronjob": "",
      "scope_ingress": "k-8-s-test-scope-test-scope-123-internal",
      "scope_dns": "k8s-test-app-test-scope-test-scope-123-dns",
      "serving_cert": "d-test-scope-123",
      "blue_deployment": "",
      "blue_service": ""
    }
  }'

  assert_json_equal "$CONTEXT" "$expected_json" "Complete CONTEXT (private)"
}

@test "build_context: private visibility displays correct summary" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.scope.capabilities.visibility = "private"')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "📋 Scope: test-scope-123 | Visibility: private | Domain: test.nullapps.io"
  assert_contains "$output" "📋 Namespace: default-namespace | Region: us-east-1 | Gateway: co-gateway-private | ALB: co-balancer-private"
}

# =============================================================================
# Exported variables
# =============================================================================
@test "build_context: exports NRN IDs from scope nrn" {
  source "$SCRIPT"

  assert_equal "$ORGANIZATION_ID" "100"
  assert_equal "$ACCOUNT_ID" "200"
  assert_equal "$NAMESPACE_ID" "300"
  assert_equal "$APPLICATION_ID" "400"
}

@test "build_context: exports all expected environment variables" {
  source "$SCRIPT"

  assert_equal "$DNS_TYPE" "route53"
  assert_equal "$ALB_RECONCILIATION_ENABLED" "false"
  assert_equal "$DEPLOYMENT_MAX_WAIT_IN_SECONDS" "600"
  assert_equal "$SCOPE_VISIBILITY" "public"
  assert_equal "$SCOPE_DOMAIN" "test.nullapps.io"
  assert_equal "$INGRESS_VISIBILITY" "internet-facing"
  assert_equal "$GATEWAY_NAME" "co-gateway-public"
  assert_equal "$REGION" "us-east-1"
}

@test "build_context: creates OUTPUT_DIR" {
  source "$SCRIPT"

  assert_equal "$OUTPUT_DIR" "$NP_OUTPUT_DIR/output/test-scope-123"
  assert_directory_exists "$OUTPUT_DIR"
}

@test "build_context: uses SERVICE_PATH when NP_OUTPUT_DIR is not set" {
  unset NP_OUTPUT_DIR

  source "$SCRIPT"

  assert_equal "$OUTPUT_DIR" "$SERVICE_PATH/output/test-scope-123"
  assert_directory_exists "$OUTPUT_DIR"
}

# =============================================================================
# Namespace validation
# =============================================================================
@test "build_context: creates namespace when it does not exist and creation is enabled" {
  kubectl() {
    case "$1" in
      get)
        if [ "$2" = "namespace" ]; then
          return 1
        fi
        ;;
      *)
        echo "kubectl $*"
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Validating namespace 'default-namespace' exists..."
  assert_contains "$output" "❌ Namespace 'default-namespace' does not exist in the cluster"
  assert_contains "$output" "📝 Creating namespace 'default-namespace'..."
  assert_contains "$output" "✅ Namespace 'default-namespace' created successfully"
}

# A pattern renders test-namespace, missing when the resolver looks it up. With
# $1 "before" it exists by build_context's own check; otherwise its create finds
# it already there. Either way its nullplatform label is $2
rendered_namespace_appears() {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].cluster.namespace = "{.namespace.slug}"')
  export APPEARS="$1" APPEARED_LABEL="$2"
  kubectl() {
    case "$*" in
      "get namespace test-namespace") [ "$APPEARS" = "before" ] ;;
      "get namespace test-namespace -o "*) printf '%s' "$APPEARED_LABEL" ;;
      "create -f -") cat >/dev/null; echo 'Error from server (AlreadyExists): namespaces "test-namespace" already exists' >&2; return 1 ;;
      "create namespace "*) echo "kind: Namespace" ;;
      "label --local "*) cat ;;
      *) return 0 ;;
    esac
  }
  np_scope_failure() { echo "FAILURE $1"; }
  export -f kubectl np_scope_failure
}

@test "build_context: a rendered namespace created meanwhile by nullplatform is used" {
  local appears
  for appears in during before; do
    rendered_namespace_appears "$appears" "true"

    run bash -c 'source "$SCRIPT" && echo "k8s_namespace=$(echo "$CONTEXT" | jq -r .k8s_namespace)"'

    [ "$status" -eq 0 ]
    assert_contains "$output" "k8s_namespace=test-namespace"
  done
}

@test "build_context: a rendered namespace created meanwhile outside nullplatform is not adopted" {
  local appears
  for appears in during before; do
    rendered_namespace_appears "$appears" ""

    run bash -c 'source "$SCRIPT"'

    [ "$status" -eq 1 ]
    assert_contains "$output" "FAILURE NamespaceNotManaged"
    assert_contains "$output" "kubectl label namespace test-namespace nullplatform=true"
  done
}

@test "build_context: fails when the label of a rendered namespace cannot be read" {
  rendered_namespace_appears "before" ""
  kubectl() {
    case "$*" in
      "get namespace test-namespace -o "*) echo "the server is currently unable to handle the request" >&2; return 1 ;;
      *) return 0 ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  assert_contains "$output" "FAILURE NamespaceUnreadable"
  assert_contains "$output" "Could not read namespace 'test-namespace': the server is currently unable to handle the request"
}

@test "build_context: a fixed namespace created meanwhile is used without checking its label" {
  kubectl() {
    case "$*" in
      "get namespace default-namespace") return 1 ;;
      "create -f -") cat >/dev/null; echo 'Error from server (AlreadyExists): namespaces "default-namespace" already exists' >&2; return 1 ;;
      "create namespace "*) echo "kind: Namespace" ;;
      "label --local "*) cat ;;
      "get namespace default-namespace -o "*) echo "unexpected label read" >&2; return 1 ;;
      *) return 0 ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ Namespace 'default-namespace' created successfully"
}

@test "build_context: a pattern keeps a legacy scope in the unlabeled nullplatform namespace" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].cluster.namespace = "{.namespace.slug}"')
  kubectl() {
    case "$*" in
      "get deployments,services,cronjobs,jobs -A "*) printf 'nullplatform\n' ;;
      "get namespace nullplatform -o "*) printf '' ;;
      *) return 0 ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT" && echo "k8s_namespace=$(echo "$CONTEXT" | jq -r .k8s_namespace)"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "k8s_namespace=nullplatform"
}

@test "build_context: fails when the namespace cannot be created" {
  kubectl() {
    case "$*" in
      "get "*) return 1 ;;
      "create -f -") cat >/dev/null; echo 'namespaces is forbidden' >&2; return 1 ;;
      *) echo "kind: Namespace" ;;
    esac
  }
  np_scope_failure() { echo "FAILURE $1"; }
  export -f kubectl np_scope_failure

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  assert_contains "$output" "FAILURE NamespaceCreateFailed"
  assert_contains "$output" "Could not create namespace 'default-namespace': namespaces is forbidden"
}

@test "build_context: fails when namespace does not exist and creation is disabled" {
  kubectl() {
    if [ "$1" = "get" ] && [ "$2" = "namespace" ]; then
      return 1
    fi
    return 0
  }
  export -f kubectl
  export CREATE_K8S_NAMESPACE_IF_NOT_EXIST="false"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Namespace 'default-namespace' does not exist in the cluster"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The namespace does not exist and automatic creation is disabled"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "Create the namespace manually: kubectl create namespace default-namespace"
  assert_contains "$output" "Or set CREATE_K8S_NAMESPACE_IF_NOT_EXIST=true in values.yaml"
  [[ "$output" != *"kubectl label namespace"* ]]
}

@test "build_context: with a pattern and creation disabled, the hint also labels the namespace" {
  rendered_namespace_appears "never" ""
  export CREATE_K8S_NAMESPACE_IF_NOT_EXIST="false"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  assert_contains "$output" "Create the namespace manually: kubectl create namespace test-namespace"
  assert_contains "$output" "and label it, since a pattern renders it: kubectl label namespace test-namespace nullplatform=true"
}

@test "build_context: CREATE_K8S_NAMESPACE_IF_NOT_EXIST resolves from provider" {
  kubectl() {
    if [ "$1" = "get" ] && [ "$2" = "namespace" ]; then
      return 1
    fi
    return 0
  }
  export -f kubectl
  unset CREATE_K8S_NAMESPACE_IF_NOT_EXIST

  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {
    "cluster": {
      "create_namespace_if_not_exist": "false"
    }
  }')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Namespace 'default-namespace' does not exist in the cluster"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The namespace does not exist and automatic creation is disabled"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "Create the namespace manually: kubectl create namespace default-namespace"
  assert_contains "$output" "Or set CREATE_K8S_NAMESPACE_IF_NOT_EXIST=true in values.yaml"
}

# =============================================================================
# Namespace resolution: existing scopes stay, the configured value may be a
# pattern (cluster.namespace = {.namespace.slug})
# =============================================================================
set_configured_namespace() {
  export CONTEXT=$(echo "$CONTEXT" | jq --arg ns "$1" '.providers["container-orchestration"].cluster.namespace = $ns')

  # Empty cluster: no scope objects, no namespaces yet
  kubectl() {
    case "$1 $2" in
      "get namespace")
        [ "$#" -gt 3 ] && return 0
        return 1 ;;
      get*)
        return 0 ;;
      *)
        echo "kubectl $*" >> "$NP_OUTPUT_DIR/kubectl.log"
        return 0 ;;
    esac
  }
  export -f kubectl
}

# Cluster where the scope already has objects in the given namespace
scope_runs_in() {
  export SCOPE_NAMESPACE="$1"
  kubectl() {
    case "$1 $2" in
      "get deployments,services,cronjobs,jobs") printf '%s' "$SCOPE_NAMESPACE" ;;
      "get namespace") printf '%s/true' "$3" ;;  # created by nullplatform
      *) return 0 ;;
    esac
  }
  export -f kubectl
}

@test "build_context: a namespace pattern creates the namespace of the nullplatform namespace" {
  set_configured_namespace "{.namespace.slug}"

  run bash -c 'source "$SCRIPT" && echo "k8s_namespace=$(echo "$CONTEXT" | jq -r .k8s_namespace)"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Creating namespace 'test-namespace'..."
  assert_contains "$output" "k8s_namespace=test-namespace"
}

@test "build_context: a namespace pattern keeps an existing scope in its namespace" {
  set_configured_namespace "{.namespace.slug}"
  scope_runs_in "default-namespace"

  run bash -c 'source "$SCRIPT" && echo "k8s_namespace=$(echo "$CONTEXT" | jq -r .k8s_namespace)"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "k8s_namespace=default-namespace"
}

@test "build_context: an existing scope stays in its namespace when the configured namespace changes" {
  set_configured_namespace "new-namespace"
  scope_runs_in "old-namespace"

  run bash -c 'source "$SCRIPT" && echo "k8s_namespace=$(echo "$CONTEXT" | jq -r .k8s_namespace)"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "k8s_namespace=old-namespace"
}

@test "build_context: a scope in the K8S_NAMESPACE namespace stays there when container-orchestration names another one" {
  set_configured_namespace "ns-c"
  export K8S_NAMESPACE="ns-b"
  kubectl() {
    case "$1 $2" in
      "get deployments,services,cronjobs,jobs") printf '%s' "ns-b" ;;
      "get namespace") printf '%s/' "$3" ;;  # created outside nullplatform, no label
      *) return 0 ;;
    esac
  }
  export -f kubectl

  run bash -c 'source "$SCRIPT" && echo "k8s_namespace=$(echo "$CONTEXT" | jq -r .k8s_namespace)"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "k8s_namespace=ns-b"
}

# =============================================================================
# COMPONENT truncation
# =============================================================================
@test "build_context: COMPONENT truncates to 63 chars ending with alphanumeric" {
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .namespace.slug = "very-long-namespace-slug-that-goes-on" |
    .application.slug = "and-on-with-app-slug-extending-past-limit"
  ')

  source "$SCRIPT"

  local component=$(echo "$CONTEXT" | jq -r .component)
  [ ${#component} -le 63 ]
  [[ "$component" =~ [a-zA-Z0-9]$ ]]
}

# =============================================================================
# Scope-configurations override (end-to-end)
# =============================================================================
@test "build_context: scope-configurations override produces correct CONTEXT" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {
    "cluster": {
      "namespace": "scope-ns"
    },
    "networking": {
      "domain_name": "scope-domain.io",
      "application_domain": "true",
      "gateway_public_name": "scope-gw-public",
      "balancer_public_name": "scope-alb-public"
    }
  }')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r .k8s_namespace)" "scope-ns"
  assert_equal "$(echo "$CONTEXT" | jq -r .gateway_name)" "scope-gw-public"
  assert_equal "$(echo "$CONTEXT" | jq -r .alb_name)" "scope-alb-public"
  assert_equal "$GATEWAY_NAME" "scope-gw-public"
}

# =============================================================================
# Gateway namespace and additional gateways
# =============================================================================
@test "build_context: gateway namespace defaults to gateways" {
  unset GATEWAY_NAMESPACE

  source "$SCRIPT"

  assert_equal "$GATEWAY_NAMESPACE" "gateways"
  assert_equal "$(echo "$CONTEXT" | jq -r .gateway_namespace)" "gateways"
}

@test "build_context: gateway namespace comes from the GATEWAY_NAMESPACE env var" {
  export GATEWAY_NAMESPACE="env-gateways"

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-public","namespace":"env-gateways"}]'
}

@test "build_context: gateway namespace from container-orchestration wins over the env var" {
  export GATEWAY_NAMESPACE="env-gateways"
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.namespace = "co-gateways"')

  source "$SCRIPT"

  assert_equal "$GATEWAY_NAMESPACE" "co-gateways"
  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-public","namespace":"co-gateways"}]'
}

@test "build_context: gateway namespace from scope-configurations wins over container-orchestration" {
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["container-orchestration"].gateway.namespace = "co-gateways"
    | .providers["scope-configurations"].networking.gateway_namespace = "scope-gateways"')

  source "$SCRIPT"

  assert_equal "$GATEWAY_NAMESPACE" "scope-gateways"
  assert_equal "$(echo "$CONTEXT" | jq -r .gateway_namespace)" "scope-gateways"
}

@test "build_context: public scopes add the additional public gateways after the main one" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking = {
    "additional_public_gateways": [{"name": "partners", "namespace": "edge"}, {"name": "mobile"}],
    "additional_private_gateways": [{"name": "never-used", "namespace": "edge"}]
  }')

  run bash -c 'source "$SCRIPT"; echo "$CONTEXT" | jq -c .gateways'

  [ "$status" -eq 0 ]
  assert_contains "$output" "📋 Gateways: gateways/co-gateway-public, edge/partners, gateways/mobile"
  assert_contains "$output" '[{"name":"co-gateway-public","namespace":"gateways"},{"name":"partners","namespace":"edge"},{"name":"mobile","namespace":"gateways"}]'
}

@test "build_context: private scopes add the additional private gateways" {
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .scope.capabilities.visibility = "private"
    | .providers["container-orchestration"].gateway.additional_private_gateways = [{"name": "vpn", "namespace": "corp"}]
    | .providers["container-orchestration"].gateway.additional_public_gateways = [{"name": "never-used", "namespace": "edge"}]')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-private","namespace":"gateways"},{"name":"vpn","namespace":"corp"}]'
}

@test "build_context: additional gateways from scope-configurations win over container-orchestration" {
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["container-orchestration"].gateway.additional_public_gateways = [{"name": "co-extra", "namespace": "edge"}]
    | .providers["scope-configurations"].networking.additional_public_gateways = [{"name": "scope-extra", "namespace": "edge"}]')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-public","namespace":"gateways"},{"name":"scope-extra","namespace":"edge"}]'
}

@test "build_context: additional gateways inherit the configured gateway namespace" {
  export CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["container-orchestration"].gateway.namespace = "co-gateways"
    | .providers["container-orchestration"].gateway.additional_public_gateways = [{"name": "partners"}, {"name": "mobile", "namespace": ""}]')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-public","namespace":"co-gateways"},{"name":"partners","namespace":"co-gateways"},{"name":"mobile","namespace":"co-gateways"}]'
}

@test "build_context: an additional gateway equal to the main one is not repeated" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.additional_public_gateways = [
    {"name": "co-gateway-public", "namespace": "gateways"},
    {"name": "partners", "namespace": "edge"},
    {"name": "partners", "namespace": "edge"}
  ]')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-public","namespace":"gateways"},{"name":"partners","namespace":"edge"}]'
}

@test "build_context: an empty additional gateways list keeps only the main gateway" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.additional_public_gateways = []')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-public","namespace":"gateways"}]'
}

@test "build_context: invalid additional gateways keep only the main gateway and are flagged" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.additional_public_gateways = [{"namespace": "edge"}]')

  run bash -c 'source "$SCRIPT"; echo "gateways=$(echo "$CONTEXT" | jq -c .gateways)"; echo "flag=$INVALID_ADDITIONAL_GATEWAYS"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "⚠️  Ignoring invalid additional_public_gateways: ["
  assert_contains "$output" 'gateways=[{"name":"co-gateway-public","namespace":"gateways"}]'
  assert_contains "$output" 'flag=['
}

@test "build_context: additional gateways that are not a list are flagged" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.additional_public_gateways = "partners,mobile"')

  run bash -c 'source "$SCRIPT"; echo "flag=$INVALID_ADDITIONAL_GATEWAYS"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "⚠️  Ignoring invalid additional_public_gateways: partners,mobile"
  assert_contains "$output" "flag=partners,mobile"
}

@test "build_context: a gateway name that is not a Kubernetes name is flagged" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.additional_public_gateways = [{"name": "gw\n  - name: evil", "namespace": "edge"}]')

  source "$SCRIPT"

  [ -n "$INVALID_ADDITIONAL_GATEWAYS" ]
  assert_equal "$(echo "$CONTEXT" | jq -c .gateways)" '[{"name":"co-gateway-public","namespace":"gateways"}]'
}

@test "build_context: a gateway namespace that is not a Kubernetes namespace is flagged" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.additional_public_gateways = [{"name": "partners", "namespace": 42}]')

  source "$SCRIPT"

  [ -n "$INVALID_ADDITIONAL_GATEWAYS" ]
}

@test "build_context: valid additional gateways are not flagged" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.additional_public_gateways = [{"name": "partners.v2", "namespace": "edge-1"}]')

  source "$SCRIPT"

  assert_equal "$INVALID_ADDITIONAL_GATEWAYS" ""
  assert_equal "$(echo "$CONTEXT" | jq -c '.gateways[1]')" '{"name":"partners.v2","namespace":"edge-1"}'
}

@test "build_context: public scope without domain_name defaults to nullapps.io with a warning" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers[]?.networking.domain_name, .providers[]?.networking.private_domain_name) | .scope.capabilities.visibility = "public"')

  run bash -c 'source "$SCRIPT" && echo "DOMAIN=$DOMAIN"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "Using the default domain nullapps.io for scope (visibility: public)"
  assert_contains "$output" "Set networking.domain_name (or networking.private_domain_name for private scopes) in scope-configurations or cloud-providers"
  assert_contains "$output" "DOMAIN=nullapps.io"
}

@test "build_context: private scope without domain defaults to nullapps.io with a warning" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers[]?.networking.domain_name, .providers[]?.networking.private_domain_name) | .scope.capabilities.visibility = "private"')

  run bash -c 'source "$SCRIPT" && echo "DOMAIN=$DOMAIN"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "Using the default domain nullapps.io for scope (visibility: private)"
  assert_contains "$output" "DOMAIN=nullapps.io"
}

@test "build_context: a configured domain logs no default-domain warning" {
  run bash -c 'source "$SCRIPT" && echo "DOMAIN=$DOMAIN"'

  [ "$status" -eq 0 ]
  [[ "$output" != *"Using the default domain"* ]]
  [[ "$output" != *"DOMAIN=nullapps.io"* ]]
}

# =============================================================================
# Service-to-service
# =============================================================================
@test "build_context: service-to-service is off by default and leaves the context untouched" {
  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r 'has("service_to_service")')" "false"
  assert_equal "$(echo "$CONTEXT" | jq -r '.names | has("stable_service")')" "false"
}

@test "build_context: service-to-service shared mode defaults to the private gateway, even for a public scope" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.service_to_service = {"enabled": true}')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c '.service_to_service | del(.hostnames)')" '{"enabled":true,"mode":"shared","gateway_name":"co-gateway-private","gateway_namespace":"gateways","gateway_host":"co-gateway-private-istio.gateways.svc.cluster.local","listener_prefix":"in-cluster-","cluster_domain":"cluster.local","name_pattern":"{.application.slug}-{.scope.slug}"}'
  assert_equal "$(echo "$CONTEXT" | jq -r .names.stable_service)" "test-app-test-scope"
  assert_equal "$(echo "$CONTEXT" | jq -c .service_to_service.hostnames)" '["test-app-test-scope.default-namespace.svc.cluster.local"]'
}

@test "build_context: service-to-service dedicated mode uses gateway-in-cluster and adds <svc>.<ns>, never the bare <svc>" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.service_to_service = {"enabled": true, "mode": "dedicated"}')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r .service_to_service.gateway_host)" "gateway-in-cluster-istio.gateways.svc.cluster.local"
  assert_equal "$(echo "$CONTEXT" | jq -c .service_to_service.hostnames)" '["test-app-test-scope.default-namespace.svc.cluster.local","test-app-test-scope.default-namespace"]'
}

@test "build_context: service-to-service settings from the container-orchestration provider" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.service_to_service = {"enabled": true, "mode": "dedicated", "gateway_name": "co-in-cluster", "listener_prefix": "s2s-", "cluster_domain": "corp.local"}')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c '.service_to_service | [.mode, .gateway_name, .listener_prefix, .gateway_host]')" '["dedicated","co-in-cluster","s2s-","co-in-cluster-istio.gateways.svc.corp.local"]'
}

@test "build_context: service-to-service on a public scope uses the private gateway the private ingress uses" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.service_to_service = {"enabled": true}
    | .providers["scope-configurations"].networking.gateway_private_name = "sc-gateway-private"')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c '.service_to_service | [.mode, .gateway_name]')" '["shared","sc-gateway-private"]'
}

@test "build_context: service-to-service ignores the env vars and scope-configurations" {
  export SERVICE_TO_SERVICE_ENABLED=true SERVICE_TO_SERVICE_MODE=dedicated
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].networking.service_to_service = {"enabled": true, "mode": "dedicated"}')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r 'has("service_to_service")')" "false"
  assert_equal "$(echo "$CONTEXT" | jq -r '.names | has("stable_service")')" "false"
}

@test "build_context: service-to-service fails on an unknown mode" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.service_to_service = {"enabled": true, "mode": "mesh"}')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating namespace 'default-namespace' exists...
   ✅ Namespace 'default-namespace' exists
❌ service_to_service.mode must be shared or dedicated, got: 'mesh'

🔧 How to fix:
   • Set gateway.service_to_service.mode in the container-orchestration provider to shared or dedicated
   • Use the mode the cluster's in-cluster gateway was installed with (gateway.inCluster.mode in the base chart)
EOF
)
  assert_equal "$output" "$expected"
}

@test "build_context: service-to-service enabled accepts a boolean or a string" {
  local value base="$CONTEXT"
  for value in true '"true"'; do
    export CONTEXT=$(echo "$base" | jq --argjson v "$value" '.providers["container-orchestration"].gateway.service_to_service = {"enabled": $v}')
    source "$SCRIPT"
    assert_equal "$(echo "$CONTEXT" | jq -r '.service_to_service.enabled')" "true" || return 1
  done
}

@test "build_context: service-to-service fails on an enabled value that is not a boolean" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].gateway.service_to_service = {"enabled": "yes"}')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
🔍 Validating namespace 'default-namespace' exists...
   ✅ Namespace 'default-namespace' exists
❌ service_to_service.enabled must be true or false, got: 'yes'

🔧 How to fix:
   • Set gateway.service_to_service.enabled in the container-orchestration provider to true or false
EOF
)
  assert_equal "$output" "$expected"
}
