# Additional project safeguards for the same Pod specs checked for identity.
# The API server remains authoritative for versioned Pod Security Standards.
module PodSecurity
  PREFIX = "pod-security.kubernetes.io/"
  EXPORTER = "monitoring/monitoring-prometheus-node-exporter"
  ALLOY = "logging/alloy"
  FALCO = "logging/falco-pilot"
  AUDIT = "logging/audit-reader"

  # Mixed namespaces must admit the reviewed host agents. Reject an explicit
  # privileged label as well as accidentally enforcing a level they cannot meet.
  def self.namespaces(objects, minor)
    policies = {"argocd"=>"baseline", "platform-lab"=>"restricted", "security-lab"=>"restricted",
                "cert-manager"=>"restricted", "sealed-secrets"=>"restricted", "logging"=>nil, "monitoring"=>nil}
    objects.select { |o| o["kind"] == "Namespace" }.each do |obj|
      name = obj.dig("metadata", "name")
      level = policies.delete(name) { abort "Unexpected or duplicate namespace #{name}" }
      expected = {}
      {"enforce"=>level, "warn"=>"restricted", "audit"=>"restricted"}.each do |mode, value|
        next unless value
        expected[PREFIX + mode] = value
        expected[PREFIX + mode + "-version"] = minor
      end
      labels = obj.dig("metadata", "labels").to_h.select { |key, _| key.start_with?(PREFIX) }
      abort "Review Pod Security labels on #{name} for #{minor}" unless labels == expected
    end
    abort "Missing namespace policies: #{policies.keys.join(", ")}" unless policies.empty?
  end

  # Only these consumers may see node files. Each tuple fixes the node path,
  # consumer, mount point, read-only flag and mount propagation.
  MOUNTS = {
    FALCO => [
      ["/proc", "falco", "/host/proc", true, nil],
      ["/sys/kernel/btf", "falco", "/sys/kernel/btf", true, nil],
      ["/run/k3s/containerd/containerd.sock", "falco", "/host/run/k3s/containerd/containerd.sock", true, nil]
    ],
    AUDIT => [["/var/log/project2027-audit", "alloy", "/audit", true, nil]],
    EXPORTER => [
      ["/proc", "node-exporter", "/host/proc", true, nil],
      ["/sys", "node-exporter", "/host/sys", true, nil],
      ["/", "node-exporter", "/host/root", true, "HostToContainer"]
    ],
    ALLOY => [
      ["/var/log/pods", "alloy", "/var/log/pods", true, nil],
      ["/var/lib/project2027-alloy", "alloy", "/var/lib/alloy/data", false, nil]
    ]
  }.freeze

  def self.check(obj, pod, bundle)
    ns, name = obj["metadata"].values_at("namespace", "name")
    id = "#{ns}/#{name}"
    exporter = id == EXPORTER && bundle == "monitoring"
    pilot = bundle == "security-events" && [FALCO,AUDIT].include?(id)
    agent = obj["kind"] == "DaemonSet" && (exporter || (id == ALLOY && bundle == "alloy") || pilot)
    if pilot
      node = id == FALCO ? "agent-0" : "server-0"
      abort "Review pilot scope" unless agent && pod["nodeSelector"] == {"kubernetes.io/hostname"=>"k3d-project2027-#{node}"} &&
        pod["automountServiceAccountToken"] == false && pod["securityContext"] ==
          {"runAsUser"=>0,"seccompProfile"=>{"type"=>"RuntimeDefault"}} &&
        !pod["nodeName"] && !pod["tolerations"] && !pod["shareProcessNamespace"]
    end
    abort "Unexpected host namespaces on #{id}" if pod["hostPID"] || pod["hostIPC"] ||
      pod.fetch("hostNetwork", false) != (agent && exporter)
    abort "Unsupported runtime override on #{id}" if pod["runtimeClassName"] || pod.dig("os", "name") == "windows"
    security = pod.fetch("securityContext", {})
    abort "Review Pod security defaults on #{id}" if (!pilot && security["runAsUser"] == 0) ||
      security["appArmorProfile"] || security["seLinuxOptions"] || security.dig("windowsOptions", "hostProcess") ||
      (security.key?("seccompProfile") && security.dig("seccompProfile","type") != "RuntimeDefault")
    sysctls = id == "platform-lab/nginx" ? [{"name"=>"net.ipv4.ip_unprivileged_port_start", "value"=>"80"}] : []
    abort "Review sysctls on #{id}" unless Array(security["sysctls"]) == sysctls
    volumes = Array(pod["volumes"])
    host = {}
    if id == "platform-lab/nginx"
      limits = volumes.select { |v| v["emptyDir"] }.map { |v| [v["name"], v.dig("emptyDir","sizeLimit")] }
      abort "Review bounded Nginx scratch space" unless limits.sort == [["cache","16Mi"],["run","1Mi"]]
    end
    volumes.each do |v|
      if v["hostPath"]
        type = v.dig("hostPath","path").end_with?(".sock") ? "Socket" : "Directory"
        abort "Unexpected hostPath on #{id}" unless agent && v.dig("hostPath","type") == (exporter ? nil : type)
        host[v["name"]] = v.dig("hostPath", "path")
      elsif (v.keys - %w[name configMap downwardAPI emptyDir persistentVolumeClaim projected secret]).any?
        abort "Unreviewed volume on #{id}"
      end
    end

    # These CRs provide Pod defaults. The Operator adds the main containers
    # and config reloaders at runtime. Review any future custom overrides.
    if %w[Prometheus Alertmanager].include?(obj["kind"])
      abort "Check Operator-generated workload #{id}" unless security["runAsNonRoot"] == true &&
        security["runAsUser"].to_i > 0 && security.dig("seccompProfile", "type") == "RuntimeDefault" &&
        %w[containers initContainers ephemeralContainers].all? { |k| Array(pod[k]).empty? }
      return
    end

    mounts = []
    %w[containers initContainers ephemeralContainers].each do |kind|
      Array(pod[kind]).each do |c|
        label = "#{id}/#{c["name"]}"
        sc = c.fetch("securityContext", {})
        effective = security.merge(sc)
        identity = pilot ? effective["runAsUser"] == 0 : effective["runAsNonRoot"] == true && effective["runAsUser"] != 0
        abort "Review identity or seccomp on #{label}" unless identity && effective.dig("seccompProfile", "type") == "RuntimeDefault"
        additions = pilot && id == FALCO ? %w[BPF PERFMON SYS_RESOURCE SYS_PTRACE] : []
        abort "Review privilege or filesystem on #{label}" unless !sc["privileged"] &&
          sc["allowPrivilegeEscalation"] == false && sc["readOnlyRootFilesystem"] == true &&
          sc.dig("capabilities", "drop") == ["ALL"] && Array(sc.dig("capabilities", "add")) == additions
        abort "Review Linux security override on #{label}" if sc["procMount"] == "Unmasked" ||
          effective["seLinuxOptions"] || effective["appArmorProfile"] || effective.dig("windowsOptions","hostProcess")
        Array(c["ports"]).each do |port|
          next unless port["hostPort"].to_i > 0 || port["hostIP"]
          abort "Explicit host port on #{label}"
        end
        hooks = c.fetch("lifecycle", {}).values
        probes = c.values_at("readinessProbe", "livenessProbe", "startupProbe")
        (probes + hooks).compact.each do |probe|
          %w[httpGet tcpSocket].each do |method|
            address = probe.dig(method, "host")
            next if address.to_s.empty?
            abort "Unexpected probe host on #{label}" unless agent && exporter && c["name"] == "node-exporter" &&
              address == "127.0.0.1" && method == "httpGet" && probe.dig(method, "port") == 8100
          end
        end
        Array(c["volumeMounts"]).each do |m|
          abort "Bidirectional mount on #{label}" if m["mountPropagation"] == "Bidirectional"
          next unless host.key?(m["name"])
          abort "Unexpected host subpath on #{label}" if m["subPath"] || m["subPathExpr"]
          mounts << [host[m["name"]], c["name"], m["mountPath"], m.fetch("readOnly", false), m["mountPropagation"]]
        end
      end
    end
    expected = agent ? MOUNTS.fetch(id) : []
    abort "Review node access on #{id}" unless host.size == expected.size && mounts.sort == expected.sort
    if agent
      expected_names = exporter ? %w[kube-rbac-proxy node-exporter] : ["alloy"]
      expected_names = ["falco"] if pilot && id == FALCO
      abort "Review node agent containers on #{id}" unless
        pod.fetch("containers").map { |c| c["name"] }.sort == expected_names &&
        Array(pod["initContainers"]).empty? && Array(pod["ephemeralContainers"]).empty?
    end
    if exporter
      ports = pod.fetch("containers").flat_map { |c| Array(c["ports"]).map { |p| [c["name"], p["containerPort"]] } }
      abort "Unexpected host listener on #{id}" unless ports.sort == [["kube-rbac-proxy",8888],["kube-rbac-proxy",9100]]
    end
  end
end
