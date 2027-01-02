#!/bin/bash
# Check the Falco pilot, audit stream and security alerts on the running lab.
set -euo pipefail
umask 077

# shellcheck source=scripts/live.sh
source "$(dirname "${BASH_SOURCE[0]}")/live.sh"

make status >/dev/null

security_count() {
  local q
  q=$(jq -nr --arg expr "sum(count_over_time($1 [${2:-2m}])) or vector(0)" '$expr|@uri')
  api grafana "/api/datasources/proxy/uid/loki/loki/api/v1/query?query=$q" |
    jq -er 'select(.status=="success") | .data.result[0].value[1] | tonumber'
}

case "$1" in
  security-status)
    make audit-status
    lab_kubectl -n argocd get application security-events -o json |
      jq -e '.spec.project=="logging" and .spec.source.path=="observability/security" and
        .spec.destination.namespace=="logging" and .spec.syncPolicy.automated==null and
        .status.sync.status=="Synced" and .status.health.status=="Healthy"' >/dev/null ||
      die "Review manual security-events ownership and sync health."
    # The API mirrors serviceAccountName in the deprecated serviceAccount field.
    # Remove only an identical alias before reusing the offline Pod and RBAC checks.
    lab_kubectl -n logging get ds/falco-pilot ds/audit-reader sa/falco-pilot sa/audit-reader -o json |
      jq -e '.items | select(length==4 and all(.[]; if .kind=="ServiceAccount" then
        .automountServiceAccountToken==false else
        .status.observedGeneration==.metadata.generation and .status.desiredNumberScheduled==1 and
        .status.updatedNumberScheduled==1 and .status.numberReady==1 and (.status.numberMisscheduled//0)==0 end))
        | map(if .kind=="DaemonSet" then .spec.template.spec |=
          (if .serviceAccount==.serviceAccountName then del(.serviceAccount) else . end) else . end)' |
      ruby scripts/check-rbac.rb security-events || die "Check pilot rollout, placement, accounts and host access."
    api prometheus '/api/v1/targets?state=active' | jq -e '
      [.data.activeTargets[]|select(.labels.job=="monitoring/security-events")]
      | (map(.labels.sensor)|sort)==["audit-reader","falco-pilot"] and all(.[];.health=="up")' >/dev/null ||
      die "Check the two security scrapes."
    api grafana /api/dashboards/uid/project2027-security |
      jq -e --slurpfile expected observability/grafana/dashboards/security.json '
        def queries: [.panels[]|[.id,.datasource.uid,.targets[].expr]] | sort;
        (.dashboard|queries)==($expected[0]|queries)' >/dev/null || die "Review security dashboard queries."
    audit=$(security_count '{cluster="project2027",source="k8s_audit"}')
    heartbeats=$(security_count '{cluster="project2027",source="falco"} |= "Falco internal: metrics snapshot"')
    log "Last two minutes: $audit audit records, $heartbeats Falco heartbeats."
    ((audit > 0 && heartbeats > 0)) || die "Check security pipeline freshness."
    api grafana /api/datasources/proxy/uid/loki/prometheus/api/v1/rules |
      jq -e '[.data.groups[]|select(.name=="project2027.events")|.rules[]|select(.health=="ok")|.name]
        | sort==["AuditStreamMissing","ClusterAuthorizationChanged","CriticalRuntimeDetection",
          "RepeatedAPIForbidden","RuntimeStreamMissing"]' >/dev/null || die "Check Loki security rule evaluation."
    api prometheus /api/v1/rules |
      jq -e '[.data.groups[]|select(.name=="project2027.security")|.rules[]|select(.health=="ok")|.name]
        | sort==["FalcoPilotUnavailable","SecurityEventCollectionFailure"]' >/dev/null ||
      die "Check Prometheus security rule evaluation."
    log "Security rules evaluated successfully. Check active alerts and delivery separately."
    make monitoring-alerts
    ;;
  security-test)
    [[ ${CONFIRM:-} == project2027 ]] || die "Approval and CONFIRM=project2027 required."
    pod=$(lab_kubectl -n platform-lab get pods -l app.kubernetes.io/name=nginx \
      --field-selector=spec.nodeName=k3d-project2027-agent-0,status.phase=Running -o json |
      jq -er 'select(.items|length==1)|.items[0].metadata.name')
    [[ $pod == nginx-* ]] || die "No unique Nginx target on the pilot."
    expr="{cluster=\"project2027\",source=\"falco\"} |= \"Project Nginx identity utility\" |= \"scope=platform-lab\" |= \"workload=$pod\""
    [[ $(security_count "$expr") == 0 ]] || die "Wait for the last test to leave the two-minute window."
    # Readiness probes also use exec. Exclude their earlier audit activity.
    start=$SECONDS
    lab_kubectl -n platform-lab exec "$pod" -c nginx -- id >/dev/null
    for ((i = 0; i < 18; i++)); do
      sleep 5
      count=$(security_count "$expr")
      if ((count > 0)); then
        [[ $count == 1 ]] || die "Duplicate detection. Review sensor placement."
        audit=$(security_count '{cluster="project2027",source="k8s_audit"} |= "sub=exec " |= "scope=platform-lab " |= "code=101 "' "$((SECONDS - start + 1))s")
        ((audit > 0)) || continue
        log "One attributed detection and matching namespace exec activity."
        exit
      fi
    done
    die "Missing detection or fresh exec audit activity. Check collection lag, metadata and shared-kernel visibility."
    ;;
  *) die "Unknown security action. Run make help-all." ;;
esac
