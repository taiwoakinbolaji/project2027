# Kubeconform checks shape. Check reachability separately, since a valid
# omitted peer or one misplaced dash can open an entire namespace.
module NetworkPolicy
  NAME = "app.kubernetes.io/name"
  INSTANCE = "app.kubernetes.io/instance"
  NS = "kubernetes.io/metadata.name"

  def self.labels(values)
    {"matchLabels"=>values}
  end

  def self.apps(*names)
    return labels(NAME=>names.first) if names.size == 1
    {"matchExpressions"=>[{"key"=>NAME, "operator"=>"In", "values"=>names}]}
  end

  def self.peer(selector, namespace=nil)
    result = {"podSelector"=>selector}
    result["namespaceSelector"] = labels(NS=>namespace) if namespace
    result
  end

  # Rules are compared as sets of (peer, protocol, port) tuples within
  # each direction. Reject unknown fields, ranges and implicit allow-all.
  def self.flows(rules, direction, id)
    rules.flat_map do |rule|
      abort "Unbounded rule on #{id}" unless rule.keys.sort == [direction, "ports"].sort &&
        !rule.fetch(direction).empty? && !rule.fetch("ports").empty?
      ports = rule.fetch("ports").map do |p|
        abort "Review port range on #{id}" unless (p.keys - %w[port protocol]).empty?
        [p.fetch("protocol", "TCP"), p.fetch("port")]
      end
      rule.fetch(direction).product(ports)
    end
  end

  def self.tcp(port, *peers)
    peers.map { |p| [p, ["TCP", port]] }
  end

  # Check selected backends too. Prometheus and Alertmanager Pods come
  # from the live Operator, so verify those separately in the runbook.
  def self.backend(objects, name, app, ports, instance=nil)
    template = objects.compact.find do |o|
      %w[Deployment StatefulSet DaemonSet].include?(o["kind"]) && o.dig("metadata","name") == name
    end
    labels = template&.dig("spec","template","metadata","labels") || {}
    declared = Array(template&.dig("spec","template","spec","containers")).flat_map { |c| Array(c["ports"]) }
    abort "Review NetworkPolicy selector or port for #{name}" unless labels[NAME] == app &&
      (!instance || labels[INSTANCE] == instance) && ports.all? do |number, key|
        declared.any? { |p| p["containerPort"] == number && (!key || p["name"] == key) && p.fetch("protocol","TCP") == "TCP" }
      end
  end

  def self.check(objects, bundle)
    # nil means this policy does not isolate that direction. [] isolates
    # without granting traffic. An empty target is allowed only where listed.
    expected = {}
    policy = lambda do |id, target, ingress, egress=nil|
      expected[id] = [target, ingress, egress]
    end
    dns = peer(labels("k8s-app"=>"kube-dns"), "kube-system")
    resolve = tcp(53, dns) + [[dns, ["UDP", 53]]]
    traefik = peer(apps("traefik"), "kube-system")
    prom = peer(apps("prometheus"), "monitoring")
    scraper = peer(apps("prometheus"))
    grafana = peer(apps("grafana"))
    case bundle
    when "monitoring"
      backend(objects, "monitoring-grafana", "grafana", [3000], "monitoring")
      backend(objects, "monitoring-kube-state-metrics", "kube-state-metrics", [8080])
      backend(objects, "lab-operator", "kube-prometheus-stack-prometheus-operator", [8080])
      policy.call("monitoring/monitoring-ingress", {}, [])
      queries = tcp(9090, scraper) + tcp(3100, peer(apps("loki"), "logging")) + tcp(3200, peer(apps("tempo")))
      policy.call("monitoring/grafana", apps("grafana"), tcp(3000, traefik, scraper), resolve + queries)
      policy.call("monitoring/prometheus", apps("prometheus"), tcp(9090, traefik, grafana, scraper))
      policy.call("monitoring/alertmanager", apps("alertmanager"), tcp(9093, traefik, scraper, peer(apps("loki"), "logging")))
      policy.call("monitoring/scrape-metrics",
        apps("prometheus", "alertmanager", "kube-state-metrics", "kube-prometheus-stack-prometheus-operator"),
        tcp(8080, scraper))
      policy.call("monitoring/tempo", apps("tempo"),
        tcp(3200, peer(apps("grafana","prometheus"))) + tcp(4317, peer(apps("alloy"),"logging")), [])
    when "argocd"
      {"application-controller"=>{8082=>"metrics"}, "repo-server"=>{8081=>"repo-server",8084=>"metrics"},
       "redis"=>{6379=>"redis"}, "server"=>{8080=>"server",8083=>"metrics"}}.each do |component, ports|
        name = "argocd-#{component}"
        backend(objects, name, name, ports, "argocd")
      end
      argo = ->(name) { labels(NAME=>"argocd-#{name}", INSTANCE=>"argocd") }
      # These two upstream rules support a namespace selector only.
      metrics = tcp("metrics", {"namespaceSelector"=>labels(NS=>"monitoring")})
      policy.call("argocd/argocd-application-controller", argo.call("application-controller"), metrics)
      policy.call("argocd/argocd-server", argo.call("server"), tcp(8080, traefik) + tcp(8083, prom))
      clients = %w[server application-controller].map { |name| peer(argo.call(name)) }
      policy.call("argocd/argocd-repo-server", argo.call("repo-server"),
        metrics + tcp("repo-server", *clients, peer(argo.call("applicationset-controller"))))
      policy.call("argocd/argocd-redis", argo.call("redis"),
        tcp("redis", *clients, peer(argo.call("repo-server"))))
    when "tempo", "alloy", "loki"
      ports = {"tempo"=>[3200,4317], "alloy"=>[12345,4317,4318], "loki"=>[3100,9095]}
      backend(objects, bundle, bundle, ports.fetch(bundle))
    when "logging"
      loki = peer(apps("loki"))
      policy.call("logging/isolate", {}, [], resolve)
      policy.call("logging/loki", apps("loki"),
        tcp(3100, peer(apps("alloy","audit-reader")), peer(apps("grafana","prometheus"), "monitoring")) +
        tcp(9095, loki), tcp(9095, loki) + tcp(9093, peer(apps("alertmanager"), "monitoring")))
      policy.call("logging/audit-reader", apps("audit-reader"), tcp(12345, prom), tcp(3100, loki))
      policy.call("logging/falco-pilot", apps("falco-pilot"), tcp(8765, prom))
      policy.call("logging/alloy", apps("alloy"), tcp(12345, prom) + tcp(4317, traefik) + tcp(4318, traefik),
        tcp(3100, loki) + tcp(4317, peer(apps("tempo"), "monitoring")))
    when "project", "sealed-secrets"
      backend(objects, "sealed-secrets", "sealed-secrets", [8080,8081]) if bundle == "sealed-secrets"
      # Exact server Flannel /32. A CIDR change needs a route review.
      policy.call("sealed-secrets/sealed-secrets", {}, tcp(8081, prom) +
        tcp(8080, {"ipBlock"=>{"cidr"=>"10.42.0.0/32"}}))
      if bundle == "project"
        policy.call("cert-manager/cert-manager", {}, tcp(9402, prom) +
          tcp(10250, {"ipBlock"=>{"cidr"=>"10.42.0.0/32"}}))
        server = labels("exercise"=>"policy-server")
        client = labels("exercise"=>"policy-client")
        policy.call("security-lab/deny-server-ingress", server, [])
        policy.call("security-lab/allow-client-http", server,
          tcp(80, peer(labels("exercise"=>"policy-client", "access"=>"http"))))
        policy.call("security-lab/client-http-and-dns", client, nil, resolve + tcp(80, peer(server)))
      end
    end

    objects.compact.each do |obj|
      next unless obj["kind"] == "NetworkPolicy"
      id = obj.fetch("metadata").values_at("namespace", "name").join("/")
      target, ingress, egress = expected.delete(id) { abort "Unexpected or duplicate NetworkPolicy #{id}" }
      spec = obj.fetch("spec")
      types = []
      types << "Ingress" if ingress
      types << "Egress" if egress
      abort "Review NetworkPolicy boundary on #{id}" unless obj["apiVersion"] == "networking.k8s.io/v1" &&
        spec.fetch("podSelector") == target && spec.fetch("policyTypes").sort == types.sort &&
        (spec.keys - %w[podSelector policyTypes ingress egress]).empty?
      [[ingress,"ingress","from"], [egress,"egress","to"]].each do |wanted, key, direction|
        actual = flows(spec.fetch(key, []), direction, id)
        abort "Review #{key} peers or ports on #{id}" unless actual.size == Array(wanted).size &&
          (actual - Array(wanted)).empty? && (Array(wanted) - actual).empty?
      end
      next unless bundle == "monitoring"
      wave = id == "monitoring/monitoring-ingress" ? "-1" : "-2"
      abort "Review policy ordering on #{id}" unless obj.dig("metadata","annotations","argocd.argoproj.io/sync-wave") == wave
    end
    abort "Missing NetworkPolicy: #{expected.keys.join(", ")}" unless expected.empty?
  end
end
