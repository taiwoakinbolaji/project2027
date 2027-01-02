# Cross-check the signed render, manual sync boundaries and each TLS consumer.
require "yaml"
require "json"

def read(path)
  YAML.safe_load(File.read(path))
end

pods = JSON.parse(File.read(ARGV.fetch(0)))
deployments = pods.select { |o| o["kind"] == "Deployment" }
abort "Unexpected controller set" unless deployments.size == 3 && deployments.all? do |obj|
  pod = obj.dig("spec","template","spec")
  c = pod.fetch("containers").first
  pod["containers"].size == 1 && c["image"].match?(%r{\Aquay.io/jetstack/cert-manager-(controller|webhook|cainjector)@sha256:[0-9a-f]{64}\z}) &&
    %w[requests limits].all? { |k| c.dig("resources", k).keys.sort == %w[cpu memory] }
end
abort "Restrict discovery to Certificate" unless
  YAML.safe_load(read("bootstrap/argocd/values.yaml").dig("configs","cm","resource.inclusions")).any? { |r|
    r == {"apiGroups"=>["cert-manager.io"], "kinds"=>["Certificate"]} }
repo = "https://github.com/taiwoakinbolaji/project2027.git"
base = "environments/local/cert-manager"
%w[cert-manager lab-certificates].each do |name|
  app = read("environments/local/applications/#{name}.yaml")
  project = read("environments/local/projects/#{name}.yaml")
  controller = name == "cert-manager"
  path = controller ? "platform/cert-manager/workloads" : "#{base}/certificates"
  destinations = (controller ? [name] : %w[monitoring argocd]).map { |ns|
    {"namespace"=>ns, "server"=>"https://kubernetes.default.svc"} }
  kinds = controller ? [["","Service"],["apps","Deployment"]] : [["cert-manager.io","Certificate"]]
  abort "Review #{name} delivery scope" unless [project,app].all? { |o|
    o["metadata"]["name"] == name && o["metadata"]["namespace"] == "argocd" && !o["metadata"]["finalizers"] } &&
    project["spec"] == {"sourceRepos"=>[repo], "destinations"=>destinations, "clusterResourceWhitelist"=>[],
      "namespaceResourceWhitelist"=>kinds.map { |g,k| {"group"=>g,"kind"=>k} }} &&
    !app["operation"] && app["spec"] == {"project"=>name, "destination"=>destinations.first,
      "source"=>{"repoURL"=>repo, "targetRevision"=>"main", "path"=>path},
      "syncPolicy"=>{"syncOptions"=>%w[FailOnSharedResource=true Prune=false Delete=false]}}
end

issuer = read("#{base}/issuer.yaml")
abort "Unexpected signing authority" unless issuer["kind"] == "ClusterIssuer" &&
  issuer.dig("metadata","name") == "project2027" && issuer["spec"] == {"ca"=>{"secretName"=>"project2027-ca"}}
ingress = YAML.load_stream(File.read("observability/prometheus/resources/ingress.yaml")).select { |o| o["kind"] == "Ingress" }
targets = ingress.flat_map { |o| o.dig("spec","tls") }.map { |t| [t["hosts"],t["secretName"]] }
targets << [["argocd.localhost"],"argocd-server-tls"]
names = %w[alertmanager argocd grafana prometheus]
abort "Unexpected certificate inventory" unless Dir["#{base}/certificates/*"].sort == names.map { |n| "#{base}/certificates/#{n}.yaml" }
names.each do |name|
  cert = read("#{base}/certificates/#{name}.yaml")
  ns = name == "argocd" ? name : "monitoring"
  spec = cert.fetch("spec")
  if name == "argocd"
    abort "Check Argo CD reload label" unless
      spec.delete("secretTemplate") == {"labels"=>{"app.kubernetes.io/part-of"=>"argocd"}}
  end
  abort "Review TLS contract for #{name}" unless cert["kind"] == "Certificate" &&
    cert.dig("metadata","name") == name && cert.dig("metadata","namespace") == ns &&
    cert.dig("metadata","annotations") == {"argocd.argoproj.io/sync-options"=>"Prune=false,Delete=false"} &&
    targets.delete([spec["dnsNames"],spec["secretName"]]) && spec == {
      "secretName"=>name == "argocd" ? "argocd-server-tls" : "#{name}-managed-tls",
      "issuerRef"=>{"group"=>"cert-manager.io","kind"=>issuer["kind"],"name"=>issuer["metadata"]["name"]},
      "dnsNames"=>["#{name}.localhost"], "duration"=>"2160h", "renewBefore"=>"720h",
      "revisionHistoryLimit"=>2, "privateKey"=>{"algorithm"=>"ECDSA","size"=>256,"rotationPolicy"=>"Always"},
      "usages"=>["digital signature","server auth"]}
end
abort "Unknown TLS endpoint" unless targets.empty?
policy, binding = YAML.load_stream(File.read("#{base}/admission.yaml"))
abort "Check issuance restrictions" unless policy.dig("spec","failurePolicy") == "Fail" &&
  policy.dig("spec","validations").size == 4 && binding["spec"] ==
    {"policyName"=>policy.dig("metadata","name"),"validationActions"=>["Deny"]}
