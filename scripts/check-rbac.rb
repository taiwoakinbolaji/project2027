# Kubeconform checks shape. This review boundary checks the meaning of each
# grant, including the Cartesian product of groups, resources and verbs.
require "json"
require_relative "pod-security"
require_relative "network-policy"

GROUP = "rbac.authorization.k8s.io"
READ = %w[get list watch]
WRITE = %w[create patch update]
CONTROLLER = "argocd/argocd-application-controller"
SEALER = "sealed-secrets/sealed-secrets"

# Binding namespace/name => subject. A leading slash denotes a cluster binding.
# Names match the referenced role except for the three mappings below.
BINDINGS = {
  "cert-manager/cert-manager-writer" => CONTROLLER,
  "monitoring/lab-certificate-writer" => CONTROLLER,
  "argocd/lab-certificate-writer" => CONTROLLER,
  "platform-lab/argocd-lab-writer" => CONTROLLER,
  "platform-lab/argocd-lab-viewer" => "argocd/argocd-server",
  "platform-lab/platform-reader-binding" => "platform-lab/platform-reader",
  "logging/logging-writer" => CONTROLLER,
  "monitoring/monitoring-writer" => CONTROLLER,
  "monitoring/lab-operator" => "monitoring/lab-operator",
  "/project2027-monitoring-operator" => "monitoring/lab-operator",
  "/project2027-kube-state-metrics" => "monitoring/monitoring-kube-state-metrics",
  "/project2027-prometheus" => "monitoring/lab-prometheus",
  "/project2027-node-metrics" => "monitoring/node-metrics",
  "sealed-secrets/sealed-secrets-writer" => CONTROLLER,
  "sealed-secrets/sealing-keys" => SEALER,
  "sealed-secrets/sealed-reconciler" => SEALER,
  "monitoring/sealed-reconciler" => SEALER,
  "monitoring/sealed-metrics-auth" => SEALER,
  "/project2027-sealed-secrets" => SEALER
}.freeze

# Core resources use the empty API group. Unknown resources and subresources
# (including exec, proxy, token minting, admission and RBAC writes) fail closed.
RESOURCES = {
  "cert-manager.io" => %w[certificates],
  "" => %w[configmaps events namespaces nodes nodes/metrics persistentvolumeclaims
           persistentvolumes pods resourcequotas limitranges secrets serviceaccounts
           services services/finalizers services/monitoring-prometheus-node-exporter],
  "apps" => %w[daemonsets deployments replicasets statefulsets],
  "extensions" => %w[deployments],
  "argoproj.io" => %w[applications appprojects applicationsets applicationsets/status applicationsets/finalizers],
  "authentication.k8s.io" => %w[tokenreviews],
  "authorization.k8s.io" => %w[subjectaccessreviews],
  "bitnami.com" => %w[sealedsecrets sealedsecrets/status],
  "coordination.k8s.io" => %w[leases],
  "discovery.k8s.io" => %w[endpointslices],
  "events.k8s.io" => %w[events],
  "networking.k8s.io" => %w[ingresses networkpolicies],
  "storage.k8s.io" => %w[storageclasses],
  "traefik.io" => %w[middlewares],
  "monitoring.coreos.com" => %w[alertmanagers alertmanagerconfigs prometheuses prometheusagents
    thanosrulers servicemonitors podmonitors prometheusrules probes scrapeconfigs
    alertmanagers/finalizers prometheuses/finalizers probes/status alertmanagerconfigs/status
    alertmanagers/status prometheuses/status servicemonitors/status podmonitors/status prometheusrules/status]
}.freeze

def allowed?(role, resource, verb, names)
  if %w[monitoring/lab-certificate-writer argocd/lab-certificate-writer].include?(role)
    return resource == "certificates" && WRITE.include?(verb)
  end
  # Own-namespace exceptions from the pinned Argo chart. They must never
  # transfer to the similarly named ClusterRoles or to destination Roles.
  if role.start_with?("argocd/")
    case role
    when "argocd/argocd-redis-secret-init"
      return resource == "secrets" && (verb == "create" || (verb == "get" && names == ["argocd-redis"]))
    when "argocd/argocd-application-controller", "argocd/argocd-applicationset-controller", "argocd/argocd-server"
      return role == "argocd/argocd-server" || READ.include?(verb) if resource == "secrets"
      return READ.include?(verb) if resource == "deployments"
      return %w[applications appprojects applicationsets applicationsets/finalizers applicationsets/status
                events leases configmaps].include?(resource)
    end
    return false
  end
  if resource == "secrets"
    case role
    when "monitoring/lab-operator" then return (READ + %w[create update delete]).include?(verb)
    when "monitoring/sealed-metrics-auth" then return names == ["metrics-auth"] && %w[get update].include?(verb)
    when "sealed-secrets/sealing-keys" then return %w[get list create].include?(verb)
    else return false
    end
  end
  case role
  when "platform-lab/pod-reader" then resource == "pods" && READ.include?(verb)
  when "platform-lab/argocd-lab-writer" then %w[deployments services ingresses].include?(resource) && WRITE.include?(verb)
  when "logging/logging-writer" then %w[services configmaps serviceaccounts statefulsets daemonsets].include?(resource) && WRITE.include?(verb)
  when "sealed-secrets/sealed-secrets-writer", "cert-manager/cert-manager-writer" then %w[services deployments].include?(resource) && WRITE.include?(verb)
  when "monitoring/monitoring-writer"
    return false unless WRITE.include?(verb)
    return verb == "create" || names == ["tempo"] if resource == "statefulsets"
    return verb == "create" || names == ["metrics-auth"] if resource == "sealedsecrets"
    %w[services configmaps serviceaccounts deployments daemonsets ingresses networkpolicies middlewares
       prometheuses alertmanagers servicemonitors podmonitors prometheusrules].include?(resource)
  when "monitoring/lab-operator"
    return READ.include?(verb) if %w[pods ingresses].include?(resource)
    return %w[create patch].include?(verb) if resource == "events"
    return true if resource == "statefulsets"
    return verb != "patch" if %w[configmaps services services/finalizers endpointslices].include?(resource)
    RESOURCES["monitoring.coreos.com"].include?(resource) &&
      (READ.include?(verb) || (%w[update patch].include?(verb) &&
       (resource.include?("/") || %w[prometheuses alertmanagers].include?(resource))))
  when "/project2027-sealed-reconciler"
    (resource == "sealedsecrets" && READ.include?(verb)) ||
      (resource == "sealedsecrets/status" && verb == "update") ||
      (resource == "events" && %w[create patch].include?(verb))
  when "/project2027-sealed-secrets" then resource == "namespaces" && names == ["monitoring"] && verb == "get"
  when "/project2027-node-metrics" then %w[tokenreviews subjectaccessreviews].include?(resource) && verb == "create"
  when "/project2027-monitoring-operator"
    (resource == "storageclasses" && verb == "get") || (%w[nodes namespaces].include?(resource) && READ.include?(verb))
  when "/project2027-kube-state-metrics"
    %w[nodes namespaces pods persistentvolumes persistentvolumeclaims deployments replicasets daemonsets statefulsets].include?(resource) &&
      %w[list watch].include?(verb)
  when "/project2027-prometheus"
    (%w[nodes pods services endpointslices].include?(resource) && READ.include?(verb)) ||
      (%w[nodes/metrics services/monitoring-prometheus-node-exporter].include?(resource) && verb == "get")
  when "/argocd-server" then resource == "namespaces" && %w[get list].include?(verb)
  when "/argocd-application-controller"
    %w[services resourcequotas limitranges pods namespaces configmaps serviceaccounts persistentvolumeclaims
       deployments replicasets daemonsets statefulsets ingresses networkpolicies middlewares sealedsecrets certificates
       prometheuses alertmanagers servicemonitors podmonitors prometheusrules].include?(resource) && READ.include?(verb)
  else false
  end
end

def check_role(obj, id)
  abort "Unexpected aggregation on #{id}" if obj["aggregationRule"] ||
    obj.dig("metadata", "labels").to_h.keys.any? { |k| k.start_with?("#{GROUP}/aggregate-to-") }
  Array(obj["rules"]).each do |rule|
    if rule["nonResourceURLs"]
      next if id == "/project2027-prometheus" && rule == {"nonResourceURLs"=>["/metrics"], "verbs"=>["get"]}
      abort "Unexpected URL access on #{id}"
    end
    rule.fetch("apiGroups").product(rule.fetch("resources"), rule.fetch("verbs")).each do |group, resource, verb|
      abort "Review API group, resource, verb or name restriction on #{id}" unless
        RESOURCES.fetch(group, []).include?(resource) && (READ + WRITE + ["delete"]).include?(verb) &&
        allowed?(id, resource, verb, rule["resourceNames"])
    end
  end
end

bundle = ARGV.fetch(0)
objects = JSON.parse(STDIN.read).compact
abort "Review nested manifest lists in #{bundle}" if objects.any? { |obj| obj["kind"].to_s.end_with?("List") }
NetworkPolicy.check(objects, bundle)
accounts = {}
roles = []
bindings = []
objects.each do |obj|
  kind = obj["kind"]
  id = "#{obj.dig("metadata","namespace")}/#{obj.dig("metadata","name")}"
  if kind == "ServiceAccount"
    abort "Invalid ServiceAccount API on #{id}" unless obj["apiVersion"] == "v1"
    abort "Duplicate account #{id}" if accounts.key?(id)
    accounts[id] = obj.fetch("automountServiceAccountToken", true)
  elsif %w[ClusterRole Role ClusterRoleBinding RoleBinding].include?(kind)
    abort "Unexpected RBAC in #{bundle}" unless %w[project argocd].include?(bundle)
    abort "Invalid scope or API for #{id}" unless obj["apiVersion"] == "#{GROUP}/v1" &&
      kind.start_with?("Cluster") == id.start_with?("/")
    if kind.end_with?("Binding")
      bindings << obj
    else
      check_role(obj, id)
      roles << id
    end
  elsif kind == "Secret" && obj["type"] == "kubernetes.io/service-account-token"
    abort "Long-lived token in #{bundle}"
  end
end

# Some grants intentionally precede the chart that creates the account.
# Resolve those subjects against the pinned render in the same CI job.
case bundle
when "project"
  PodSecurity.namespaces(objects, ARGV.fetch(1))
  abort "Missing or token-enabled manual reader" unless accounts["platform-lab/platform-reader"] == false
  abort "Missing sealing identity" unless accounts.key?(SEALER)
when "monitoring", "argocd", "sealed-secrets"
  required = BINDINGS.values.uniq.select { |a| a.start_with?("#{bundle}/") }
  abort "Missing accounts in #{bundle}" unless (required - accounts.keys).empty?
end

expected = BINDINGS.dup
if bundle == "argocd"
  expected = {}
  %w[application-controller applicationset-controller redis-secret-init repo-server server].each do |name|
    expected["argocd/argocd-#{name}"] = "argocd/argocd-#{name}"
  end
  %w[application-controller server].each { |name| expected["/argocd-#{name}"] = "argocd/argocd-#{name}" }
end
references = bindings.map do |obj|
  ns, name = obj["metadata"].values_at("namespace", "name")
  id = "#{ns}/#{name}"
  target = {"platform-reader-binding"=>"pod-reader", "argocd-lab-viewer"=>"view",
            "sealed-reconciler"=>"project2027-sealed-reconciler"}.fetch(name, name)
  cluster = ns.nil? || %w[view project2027-sealed-reconciler].include?(target)
  subject = expected.delete(id) { abort "Unexpected or duplicate binding #{id}" }
  account_ns, account = subject.split("/")
  abort "Invalid roleRef or subject on #{id}" unless
    obj["roleRef"] == {"apiGroup"=>GROUP, "kind"=>cluster ? "ClusterRole" : "Role", "name"=>target} &&
    obj["subjects"] == [{"kind"=>"ServiceAccount", "namespace"=>account_ns, "name"=>account}]
  abort "Missing chart account #{subject}" if bundle == "argocd" && !accounts.key?(subject)
  "#{cluster ? nil : ns}/#{target}"
end
if %w[project argocd].include?(bundle)
  abort "Missing bindings: #{expected.keys.join(", ")}" unless expected.empty?
  abort "Dangling, duplicate or unbound role" unless roles.sort == (references.uniq - ["/view"]).sort
end

# The Operator creates Pods from Prometheus and Alertmanager specs.
# Check their effective defaults alongside ordinary Pod templates.
api_clients = %w[argocd/argocd-application-controller argocd/argocd-server
  argocd/argocd-applicationset-controller argocd/argocd-redis-secret-init
  monitoring/lab-operator monitoring/lab-prometheus monitoring/node-metrics
  monitoring/monitoring-kube-state-metrics sealed-secrets/sealed-secrets
  cert-manager/cert-manager cert-manager/cert-manager-webhook cert-manager/cert-manager-cainjector]
objects.each do |obj|
  spec = obj["spec"]
  next unless spec.is_a?(Hash)
  pod = case obj["kind"]
        when "Pod", "Prometheus", "Alertmanager" then spec
        when "CronJob" then spec.dig("jobTemplate","spec","template","spec")
        when "Deployment", "ReplicaSet", "DaemonSet", "StatefulSet", "Job" then spec.dig("template","spec")
        end
  next unless pod
  PodSecurity.check(obj, pod, bundle)
  ns, name = obj["metadata"].values_at("namespace", "name")
  workload = "#{ns}/#{name}"
  abort "Use serviceAccountName on #{workload}" if pod.key?("serviceAccount")
  account = "#{ns}/#{pod.fetch("serviceAccountName", "default")}"
  expected_name = case workload
                  when "monitoring/monitoring-prometheus-node-exporter" then "node-metrics"
                  when "argocd/argocd-redis", "platform-lab/nginx", "platform-lab/storage-demo",
                       "platform-lab/network-client" then "default"
                  else name
                  end
  abort "Wrong or missing ServiceAccount on #{workload}" unless account == "#{ns}/#{expected_name}" &&
    (accounts.key?(account) || expected_name == "default")
  auto = pod.fetch("automountServiceAccountToken", accounts.fetch(account, true))
  explicit = Array(pod["volumes"]).any? do |vol|
    Array(vol.dig("projected","sources")).any? { |source| source.key?("serviceAccountToken") }
  end
  abort "Review API token on #{workload}" if explicit || auto != api_clients.include?(account)
end
