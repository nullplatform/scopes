#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/verify_ingress_reconciliation - ingress verification
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export K8S_NAMESPACE="test-namespace"
  export SCOPE_ID="scope-123"
  export INGRESS_VISIBILITY="internet-facing"
  export REGION="us-east-1"
  export ALB_RECONCILIATION_ENABLED="false"
  export MAX_WAIT_SECONDS=1
  export CHECK_INTERVAL=0

  export CONTEXT='{
    "scope": {
      "slug": "my-app",
      "domain": "app.example.com",
      "domains": []
    },
    "alb_name": "k8s-test-alb",
    "deployment": {
      "strategy": "rolling"
    },
    "names": {
      "scope_ingress": "k-8-s-my-app-scope-123-internet-facing"
    }
  }'
}

teardown() {
  unset CONTEXT
}

# =============================================================================
# Success Case
# =============================================================================
@test "verify_ingress_reconciliation: succeeds with correct logging" {
  run bash -c "
    kubectl() {
      case \"\$1\" in
        get)
          if [[ \"\$2\" == \"ingress\" ]]; then
            echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
            return 0
          elif [[ \"\$2\" == \"events\" ]]; then
            echo '{\"items\": [{\"type\": \"Normal\", \"reason\": \"SuccessfullyReconciled\", \"message\": \"Ingress reconciled\", \"involvedObject\": {\"resourceVersion\": \"12345\"}, \"lastTimestamp\": \"2024-01-01T00:00:00Z\"}]}'
            return 0
          fi
          ;;
      esac
      return 0
    }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='$ALB_RECONCILIATION_ENABLED' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "📋 Ingress: k-8-s-my-app-scope-123-internet-facing | Namespace: test-namespace | Timeout: 1s"
  assert_contains "$output" "📋 ALB reconciliation disabled, checking cluster events only"
  assert_contains "$output" "✅ Ingress successfully reconciled"
}

@test "verify_ingress_reconciliation: targets the resolved ingress name from context, not a constructed one" {
  local qualified_context='{
    "scope": {"slug": "my-app", "domain": "app.example.com", "domains": []},
    "alb_name": "k8s-test-alb",
    "deployment": {"strategy": "rolling"},
    "names": {"scope_ingress": "checkout-api-production-123456"}
  }'

  run bash -c "
    kubectl() {
      case \"\$1\" in
        get)
          if [[ \"\$2\" == \"ingress\" ]]; then
            if [[ \"\$3\" != \"checkout-api-production-123456\" ]]; then
              return 1
            fi
            echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
            return 0
          elif [[ \"\$2\" == \"events\" ]]; then
            echo '{\"items\": [{\"type\": \"Normal\", \"reason\": \"SuccessfullyReconciled\", \"message\": \"Ingress reconciled\", \"involvedObject\": {\"resourceVersion\": \"12345\"}, \"lastTimestamp\": \"2024-01-01T00:00:00Z\"}]}'
            return 0
          fi
          ;;
      esac
      return 0
    }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$qualified_context'
    export ALB_RECONCILIATION_ENABLED='$ALB_RECONCILIATION_ENABLED' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "📋 Ingress: checkout-api-production-123456 | Namespace: test-namespace | Timeout: 1s"
  assert_contains "$output" "✅ Ingress successfully reconciled"
}

@test "verify_ingress_reconciliation: skips for blue-green when ALB disabled" {
  local bg_context='{"scope":{"slug":"my-app","domain":"app.example.com"},"deployment":{"strategy":"blue_green"}}'

  run bash -c "
    kubectl() { return 0; }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL'
    export ALB_RECONCILIATION_ENABLED='false' REGION='$REGION'
    export CONTEXT='$bg_context'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "⚠️ Skipping ALB verification (ALB access needed for blue-green traffic validation)"
}

# =============================================================================
# Error Cases
# =============================================================================
@test "verify_ingress_reconciliation: fails with full troubleshooting on certificate error" {
  run bash -c "
    kubectl() {
      case \"\$1\" in
        get)
          if [[ \"\$2\" == \"ingress\" ]]; then
            echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
            return 0
          elif [[ \"\$2\" == \"events\" ]]; then
            echo '{\"items\": [{\"type\": \"Warning\", \"reason\": \"CertificateError\", \"message\": \"no certificate found for host app.example.com\", \"involvedObject\": {\"resourceVersion\": \"12345\"}, \"lastTimestamp\": \"2024-01-01T00:00:00Z\"}]}'
            return 0
          fi
          ;;
      esac
      return 0
    }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='$ALB_RECONCILIATION_ENABLED' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Certificate error detected"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "- Ingress hostname does not match any SSL/TLS certificate in ACM"
  assert_contains "$output" "- Certificate does not cover the hostname (check wildcards)"
  assert_contains "$output" "- Message: no certificate found for host app.example.com"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "- Verify hostname matches certificate in ACM"
  assert_contains "$output" "- Ensure certificate includes exact hostname or matching wildcard"
}

@test "verify_ingress_reconciliation: fails with full troubleshooting when ingress not found" {
  run bash -c "
    kubectl() {
      case \"\$1\" in
        get)
          if [[ \"\$2\" == \"ingress\" ]]; then
            return 1
          fi
          ;;
      esac
      return 0
    }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='$ALB_RECONCILIATION_ENABLED' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Failed to get ingress k-8-s-my-app-scope-123-internet-facing"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "- Ingress does not exist yet"
  assert_contains "$output" "- Namespace test-namespace is incorrect"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "- List ingresses: kubectl get ingress -n test-namespace"
}

@test "verify_ingress_reconciliation: fails when ALB not found" {
  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      echo 'An error occurred (LoadBalancerNotFound)'
      return 1
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='true' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "📋 ALB validation enabled: k8s-test-alb for domain app.example.com"
  assert_contains "$output" "⚠️  Could not find ALB: k8s-test-alb"
}

@test "verify_ingress_reconciliation: fails when cannot get ALB listeners" {
  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$1\" in
        elbv2)
          case \"\$2\" in
            describe-load-balancers)
              echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
              return 0
              ;;
            describe-listeners)
              echo 'AccessDenied: User is not authorized'
              return 1
              ;;
          esac
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='true' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "📋 ALB validation enabled: k8s-test-alb for domain app.example.com"
  assert_contains "$output" "⚠️  Could not get listeners for ALB"
}

@test "verify_ingress_reconciliation: detects weights mismatch" {
  local weights_context='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"rolling","strategy_data":{"desired_switched_traffic":50}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/123\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":80},{\"Weight\":20}]}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' VERIFY_WEIGHTS='true' REGION='$REGION'
    export CONTEXT='$weights_context'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "📋 ALB validation enabled: k8s-test-alb for domain app.example.com"
  assert_contains "$output" "📝 Checking domain: app.example.com"
  assert_contains "$output" "✅ Found rule for domain: app.example.com"
  assert_contains "$output" "❌ Weights mismatch on listener port 443: expected=50 actual=20/80"
}

@test "verify_ingress_reconciliation: skips weight check on additional port listener when blue has no service" {
  # Scenario: gRPC (port 50051) was added to scope AFTER the blue deployment was created.
  # The blue deployment has no K8s service for gRPC, so the ingress routes 100% to green.
  # The verify script should skip weight verification on the gRPC listener and check the
  # primary HTTP listener (port 443) instead.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old","capabilities":{"additional_ports":[{"port":50051,"type":"GRPC"}]}},"alb_name":"k8s-test-alb","blue_additional_port_services":{"grpc-50051":false},"deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/grpc\",\"Port\":50051},{\"ListenerArn\":\"arn:aws:listener/https\",\"Port\":443}]}'
          ;;
        describe-rules)
          if [[ \"\$4\" == *\"grpc\"* ]]; then
            echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":100}]}}]}]}'
          else
            echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          fi
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' VERIFY_WEIGHTS='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "Skipping weight check on listener port 50051"
  assert_contains "$output" "✅ Weights match on listener port 443"
  assert_contains "$output" "✅ ALB configuration validated successfully"
}

@test "verify_ingress_reconciliation: passes when multiple rules on same listener share expected weights (CLIEN-739)" {
  # Scenario: scope has main + additional HTTP port ingresses sharing the ALB listener.
  # Both rules match the same host-header and each carries blue/green target groups with
  # the same blue-green split (90/10). The pre-dedupe extractor returned "10/10/90/90"
  # and falsely failed against expected "10/90". Dedupe makes the comparison correct.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]},{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' VERIFY_WEIGHTS='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ Weights match on listener port 443"
  assert_contains "$output" "✅ ALB configuration validated successfully"
}

@test "verify_ingress_reconciliation: detects mismatch when one rule diverges from expected (CLIEN-739)" {
  # Scenario: main rule has correct 90/10 split, additional port rule has wrong 50/50 split.
  # After dedupe the unique values become 10/50/90, which does not match expected 10/90.
  # Confirms that dedupe still surfaces real misconfigurations across multiple rules.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]},{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":50},{\"Weight\":50}]}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' VERIFY_WEIGHTS='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Weights mismatch on listener port 443: expected=10/90 actual=10/50/90"
}

# =============================================================================
# Single Target Group Mode (finalize / rollback convergence gate)
# =============================================================================
@test "verify_ingress_reconciliation: fails while the rule still carries both blue and green target groups" {
  # Scenario that caused the outage: finalize wrote the single-target-group ingress but
  # the ALB rule still forwards 90/10 to blue/green. Deleting blue in that state sends
  # ~90% of requests to a target group with no healthy targets (HTTP 503). The gate must
  # not report success until the rule collapses to one target group.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "📝 Checking domain: app.example.com"
  assert_contains "$output" "still has 2 target groups on listener port 443"
}

@test "verify_ingress_reconciliation: passes when the rule forwards to a single target group" {
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"TargetGroupArn\":\"arn:aws:tg/green\"}]}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ Single target group on listener port 443"
  assert_contains "$output" "✅ ALB configuration validated successfully"
}

@test "verify_ingress_reconciliation: waits for the ALB to collapse the rule and then succeeds" {
  # The point of the gate: when the check runs before the AWS Load Balancer
  # Controller has finished reconciling, it must keep polling rather than let
  # the workflow delete the other deployment. Measured on a real ALB the
  # controller took 1.5s with 12 rules and 16.8s with 82, so the first poll
  # legitimately sees the pre-reconciliation state under load.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'
  local counter="$BATS_TEST_TMPDIR/describe_rules_calls"
  : > "$counter"

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo x >> '$counter'
          if [ \"\$(wc -l < '$counter')\" -le 1 ]; then
            # First read: the ALB still splits traffic between blue and green.
            echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          else
            # The controller has finished reconciling.
            echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"TargetGroupArn\":\"arn:aws:tg/green\"}]}}]}]}'
          fi
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='10' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 0 ]
  # Both messages must appear: the one that holds, then the one that releases.
  assert_contains "$output" "still has 2 target groups on listener port 443"
  assert_contains "$output" "✅ Single target group on listener port 443"
  assert_contains "$output" "✅ ALB configuration validated successfully"
  # More than one read proves it retried instead of getting a single lucky hit.
  [ "$(wc -l < "$counter")" -gt 1 ]
}

@test "verify_ingress_reconciliation: fails when any rule on the listener still has two target groups" {
  # A scope with main + additional HTTP port ingresses produces several rules matching the
  # same host-header. If the main rule already collapsed but another has not, the ALB has
  # not converged: the worst rule decides.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"TargetGroupArn\":\"arn:aws:tg/green\"}]}}]},{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "still has 2 target groups on listener port 443"
}

@test "verify_ingress_reconciliation: skips target group check on additional port listener when blue has no service" {
  # gRPC (50051) was added to the scope after the blue deployment was created, so the blue
  # deployment has no service for it and that listener already has a single target group
  # before the ALB converges. Trusting it would be a false positive: the primary listener
  # must decide, and here it still carries both target groups.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old","capabilities":{"additional_ports":[{"port":50051,"type":"GRPC"}]}},"alb_name":"k8s-test-alb","blue_additional_port_services":{"grpc-50051":false},"deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/grpc\",\"Port\":50051},{\"ListenerArn\":\"arn:aws:listener/https\",\"Port\":443}]}'
          ;;
        describe-rules)
          if [[ \"\$4\" == *\"grpc\"* ]]; then
            echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"TargetGroupArn\":\"arn:aws:tg/green-grpc\"}]}}]}]}'
          else
            echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          fi
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "Skipping target group check on listener port 50051"
  assert_contains "$output" "still has 2 target groups on listener port 443"
}

@test "verify_ingress_reconciliation: treats a rule without a forward action as not converged" {
  # A host-header rule answering with a fixed response has no target groups at all. Report
  # not-converged rather than success: the gate guards an irreversible deletion.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"fixed-response\",\"FixedResponseConfig\":{\"StatusCode\":\"404\"}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "still has 0 target groups on listener port 443"
}

@test "verify_ingress_reconciliation: a reconciled event does not override a failed ALB check" {
  # The controller emits SuccessfullyReconciled for the ingress object while the ALB rule
  # can still be mid-update. When ALB access is available the ALB is the authority: a
  # cluster event must never short-circuit a failed ALB validation, otherwise the gate is
  # bypassable and blue gets deleted while the rule still points at it.
  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}}}'

  run bash -c "
    kubectl() {
      case \"\$2\" in
        ingress)
          echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
          ;;
        events)
          echo '{\"items\": [{\"type\": \"Normal\", \"reason\": \"SuccessfullyReconciled\", \"message\": \"Ingress reconciled\", \"involvedObject\": {\"resourceVersion\": \"12345\"}, \"lastTimestamp\": \"2024-01-01T00:00:00Z\"}]}'
          ;;
      esac
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "still has 2 target groups on listener port 443"
  assert_contains "$output" "❌ Timeout waiting for ingress reconciliation after 1s"
  [[ "$output" != *"✅ Ingress successfully reconciled"* ]]
}

@test "verify_ingress_reconciliation: detects domain not found in ALB rules" {
  run bash -c "
    kubectl() {
      echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/123\"}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"other-domain.com\"]}]}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='true' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "📋 ALB validation enabled: k8s-test-alb for domain app.example.com"
  assert_contains "$output" "📝 Checking domain: app.example.com"
  assert_contains "$output" "❌ Domain not found in ALB rules: app.example.com"
  assert_contains "$output" "⚠️  Some domains missing from ALB configuration"
}

@test "verify_ingress_reconciliation: fails with full troubleshooting on timeout" {
  run bash -c "
    kubectl() {
      case \"\$2\" in
        ingress)
          echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
          ;;
        events)
          echo '{\"items\": []}'
          ;;
      esac
      return 0
    }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='false' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Timeout waiting for ingress reconciliation after 1s"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "- ALB Ingress Controller not running or unhealthy"
  assert_contains "$output" "- Network connectivity issues"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "- Check controller: kubectl logs -n kube-system -l app.kubernetes.io/name=aws-load-balancer-controller"
  assert_contains "$output" "- Check ingress: kubectl describe ingress k-8-s-my-app-scope-123-internet-facing -n test-namespace"
  assert_contains "$output" "📋 Recent events:"
}

@test "verify_ingress_reconciliation: fails on Error event type with error messages" {
  run bash -c "
    kubectl() {
      case \"\$2\" in
        ingress)
          echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'
          ;;
        events)
          echo '{\"items\": [{\"type\": \"Error\", \"reason\": \"SyncFailed\", \"message\": \"Failed to sync ALB\", \"involvedObject\": {\"resourceVersion\": \"12345\"}, \"lastTimestamp\": \"2024-01-01T00:00:00Z\"}]}'
          ;;
      esac
      return 0
    }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='false' REGION='$REGION'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Verifying ingress reconciliation..."
  assert_contains "$output" "📋 ALB reconciliation disabled, checking cluster events only"
  assert_contains "$output" "❌ Ingress reconciliation failed"
  assert_contains "$output" "💡 Error messages:"
  assert_contains "$output" "- Failed to sync ALB"
}

run_finalize_with_controller_event() {
  local reason="$1"
  local message="$2"
  local events_file="$BATS_TEST_TMPDIR/events.json"
  jq -n --arg reason "$reason" --arg message "$message" '{items: [
    {type: "Normal", reason: "SuccessfullyReconciled", message: "Successfully reconciled", involvedObject: {resourceVersion: "12345"}, lastTimestamp: "2024-01-01T00:00:00Z"},
    {type: "Warning", reason: $reason, message: $message, involvedObject: {resourceVersion: "12345"}, lastTimestamp: "2024-01-01T00:01:00Z"}
  ]}' > "$events_file"

  local ctx='{"scope":{"slug":"my-app","domain":"app.example.com","current_active_deployment":"deploy-old"},"alb_name":"k8s-test-alb","deployment":{"strategy":"blue_green","strategy_data":{"desired_switched_traffic":10}},"names":{"scope_ingress":"k-8-s-my-app-scope-123-internet-facing"}}'

  run bash -c "
    kubectl() {
      case \"\$2\" in
        ingress) echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}' ;;
        events) cat '$events_file' ;;
      esac
      return 0
    }
    aws() {
      case \"\$2\" in
        describe-load-balancers)
          echo 'arn:aws:elasticloadbalancing:us-east-1:123456789:loadbalancer/app/test-alb/abc123'
          ;;
        describe-listeners)
          echo '{\"Listeners\":[{\"ListenerArn\":\"arn:aws:listener/443\",\"Port\":443}]}'
          ;;
        describe-rules)
          echo '{\"Rules\":[{\"Conditions\":[{\"Field\":\"host-header\",\"Values\":[\"app.example.com\"]}],\"Actions\":[{\"Type\":\"forward\",\"ForwardConfig\":{\"TargetGroups\":[{\"Weight\":90},{\"Weight\":10}]}}]}]}'
          ;;
      esac
      return 0
    }
    np_scope_step_begin() { :; }
    np_scope_wait_heartbeat() { :; }
    np_scope_failure() { echo \"TRACE failure \$*\"; }
    np_scope_step_end() { echo \"TRACE step_end \$*\"; }
    np_scope_step_timeout() { echo \"TRACE step_timeout \$*\"; }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='1' CHECK_INTERVAL='1'
    export ALB_RECONCILIATION_ENABLED='true' EXPECT_SINGLE_TARGET_GROUP='true' REGION='$REGION'
    export CONTEXT='$ctx'
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "
}

@test "verify_ingress_reconciliation: a rule that has not converged is not reported as a missing domain" {
  run_finalize_with_controller_event "FailedDeployModel" "Failed deploy model due to RequestLimitExceeded: Rate exceeded"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Rule still has 2 target groups on listener port 443: the ALB has not finished reconciling"
  [[ "$output" != *"Domain not found in ALB rules"* ]] || false
  [[ "$output" != *"Some domains missing from ALB configuration"* ]] || false
}

@test "verify_ingress_reconciliation: fails at once naming the subnet when the ALB subnet runs out of IP addresses" {
  local message="Failed deploy model due to operation error Elastic Load Balancing v2: SetSubnets, https response error StatusCode: 400, RequestID: 9c825a5c, InvalidSubnet: Not enough IP space available in subnet-0447d54d45b7405b0. ELB requires at least 8 free IP addresses in each subnet."
  run_finalize_with_controller_event "FailedDeployModel" "$message"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Rule still has 2 target groups on listener port 443: the ALB has not finished reconciling"
  assert_contains "$output" "❌ ALB Ingress Controller is failing to sync the ALB rules for ingress k-8-s-my-app-scope-123-internet-facing"
  assert_contains "$output" "❌ Subnet subnet-0447d54d45b7405b0 has fewer than the 8 free IP addresses the ALB needs in each subnet"
  assert_contains "$output" "💡 Message: $message"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   - Free IP addresses in subnet-0447d54d45b7405b0, or move the ALB to subnets with more free addresses (alb.ingress.kubernetes.io/subnets)"
  assert_contains "$output" "TRACE failure subnet_ip_exhaustion"
  assert_contains "$output" "TRACE step_end 1 Subnet subnet-0447d54d45b7405b0 has no free IP addresses for the ALB"
  [[ "$output" == *"target groups"*"failing to sync"*"Subnet subnet-0447d54d45b7405b0"* ]] || false
  [[ "$output" != *"Potential issues with ingress"* ]] || false
  [[ "$output" != *"Timeout waiting for ingress reconciliation"* ]] || false
}

@test "verify_ingress_reconciliation: fails at once naming another invalid ingress that blocks the ALB group" {
  run_finalize_with_controller_event "FailedBuildModel" "Failed build model due to ingress: other-ns/broken-ingress: services \"missing-svc\" not found"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ ALB Ingress Controller is failing to sync the ALB rules for ingress k-8-s-my-app-scope-123-internet-facing"
  assert_contains "$output" "❌ Ingress other-ns/broken-ingress is invalid and blocks every ingress in its ALB group: services \"missing-svc\" not found"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   - Fix or delete the invalid ingress: kubectl describe ingress broken-ingress -n other-ns"
  assert_contains "$output" "TRACE failure invalid_ingress_in_group"
  assert_contains "$output" "TRACE step_end 1 ingress other-ns/broken-ingress is invalid: services \"missing-svc\" not found"
  [[ "$output" != *"Timeout waiting for ingress reconciliation"* ]] || false
}

@test "verify_ingress_reconciliation: fails at once when its own ingress is invalid" {
  run_finalize_with_controller_event "FailedBuildModel" "Failed build model due to ingress: test-namespace/k-8-s-my-app-scope-123-internet-facing: conflicting scheme: [internal internet-facing]"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Ingress k-8-s-my-app-scope-123-internet-facing is invalid: conflicting scheme: [internal internet-facing]"
  assert_contains "$output" "   - Fix or delete the invalid ingress: kubectl describe ingress k-8-s-my-app-scope-123-internet-facing -n test-namespace"
  assert_contains "$output" "TRACE failure invalid_ingress_in_group"
  [[ "$output" != *"blocks every ingress in its ALB group"* ]] || false
}

@test "verify_ingress_reconciliation: keeps waiting on an unrecognized controller sync failure" {
  run_finalize_with_controller_event "FailedDeployModel" "Failed deploy model due to RequestLimitExceeded: Rate exceeded"

  [ "$status" -eq 1 ]
  assert_contains "$output" "⚠️  ALB Ingress Controller is failing to sync the ALB rules for ingress k-8-s-my-app-scope-123-internet-facing, retrying"
  assert_contains "$output" "   - Failed deploy model due to RequestLimitExceeded: Rate exceeded"
  assert_contains "$output" "❌ Timeout waiting for ingress reconciliation after 1s"
  assert_contains "$output" "TRACE step_timeout ingress k-8-s-my-app-scope-123-internet-facing not reconciled after 1s"
  [[ "$output" != *"TRACE failure"* ]] || false
}

@test "verify_ingress_reconciliation: names a generic subnet when the controller omits the subnet id" {
  run_finalize_with_controller_event "FailedDeployModel" "Failed deploy model: Not enough IP space available. ELB requires at least 8 free IP addresses in each subnet."

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ One of the ALB subnets has fewer than the 8 free IP addresses the ALB needs in each subnet"
  assert_contains "$output" "   - Free IP addresses in the ALB subnets, or move the ALB to subnets with more free addresses (alb.ingress.kubernetes.io/subnets)"
  assert_contains "$output" "TRACE failure subnet_ip_exhaustion"
}

@test "verify_ingress_reconciliation: a warning that is not a model failure keeps the generic warning" {
  run_finalize_with_controller_event "FailedToUpdate" "Failed deploy model due to ingress: other-ns/broken-ingress: boom"

  [ "$status" -eq 1 ]
  assert_contains "$output" "⚠️  Potential issues with ingress:"
  assert_contains "$output" "   - Failed deploy model due to ingress: other-ns/broken-ingress: boom"
  assert_contains "$output" "❌ Timeout waiting for ingress reconciliation after 1s"
  [[ "$output" != *"blocks every ingress in its ALB group"* ]] || false
  [[ "$output" != *"TRACE failure"* ]] || false
}

@test "verify_ingress_reconciliation: explains a missing ingress when an earlier step left set -euo pipefail on" {
  run bash -c "
    kubectl() { [[ \"\$1 \$2\" == 'get ingress' ]] && return 1; return 0; }
    export -f kubectl
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='$ALB_RECONCILIATION_ENABLED' REGION='$REGION'
    set -euo pipefail
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Failed to get ingress k-8-s-my-app-scope-123-internet-facing"
}

@test "verify_ingress_reconciliation: explains a missing ALB when an earlier step left set -euo pipefail on" {
  run bash -c "
    kubectl() { echo '{\"metadata\": {\"resourceVersion\": \"12345\"}}'; }
    aws() { echo 'An error occurred (LoadBalancerNotFound)'; return 1; }
    export -f kubectl aws
    export K8S_NAMESPACE='$K8S_NAMESPACE' SCOPE_ID='$SCOPE_ID' INGRESS_VISIBILITY='$INGRESS_VISIBILITY'
    export MAX_WAIT_SECONDS='$MAX_WAIT_SECONDS' CHECK_INTERVAL='$CHECK_INTERVAL' CONTEXT='$CONTEXT'
    export ALB_RECONCILIATION_ENABLED='true' REGION='$REGION'
    set -euo pipefail
    source '$BATS_TEST_DIRNAME/../verify_ingress_reconciliation'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "⚠️  Could not find ALB: k8s-test-alb"
}
