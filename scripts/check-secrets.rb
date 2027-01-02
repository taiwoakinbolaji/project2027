# Reject credential objects before linting can echo their contents. Run on
# source files and local rendered packages, never on the cluster's live Secrets.
require "yaml"
require "base64"

def check_object(obj, name)
  return unless obj.is_a?(Hash)
  kind = obj["kind"].to_s
  raise "Secret" if kind == "Secret" || kind == "SecretList" || obj.key?("secretGenerator")
  # Keep source grants in the bundles consumed by the offline identity check.
  # A new file outside those roots must not silently escape validation.
  if %w[Role RoleBinding ClusterRole ClusterRoleBinding].include?(kind)
    raise "unregistered RBAC" unless name == "tests/kubernetes/security-basics/reader.yaml" ||
      name.match?(%r{\Aenvironments/local/(?:platform-lab|monitoring|logging|sealed-secrets|cert-manager)/access\.yaml\z})
  end
  if kind.end_with?("List")
    obj.fetch("items").each { |item| check_object(item, name) }
  end
  return unless kind == "SealedSecret"

  raise "unregistered source" unless ["rendered resources",
    "observability/prometheus/resources/metrics-auth.yaml"].include?(name)
  # No deprecated encrypted blobs, plaintext templates, scope broadening,
  # copied last-applied annotations or uncontrolled template metadata.
  meta = obj.fetch("metadata")
  spec = obj.fetch("spec")
  template = spec.fetch("template")
  identity = {"name" => "metrics-auth", "namespace" => "monitoring"}
  safety = {"sealedsecrets.bitnami.com/managed" => "true",
            "sealedsecrets.bitnami.com/skip-set-owner-references" => "true"}
  raise "identity" unless obj["apiVersion"] == "bitnami.com/v1alpha1" &&
    (obj.keys - %w[apiVersion kind metadata spec]).empty? &&
    meta == identity.merge("annotations" => {"argocd.argoproj.io/sync-wave" => "-2",
      "argocd.argoproj.io/sync-options" => "Prune=false,Delete=false"}) &&
    template == {"metadata" => identity.merge("annotations" => safety), "type" => "Opaque"} &&
    spec.keys.sort == %w[encryptedData template] && spec.fetch("encryptedData").keys == ["users"]
  # Envelope framing is only a sanity check. kubeseal --validate with
  # the intended controller is the authoritative cryptographic check.
  data = Base64.strict_decode64(spec["encryptedData"]["users"])
  raise "envelope" unless data.bytesize > 530 && data.unpack1("n") == 512
end

def check_stream(name, text)
  YAML.parse_stream(text).children.each do |doc|
    stream = YAML::Nodes::Stream.new
    stream.children << doc
    check_object(YAML.safe_load(stream.to_yaml, aliases: true), name)
  end
rescue StandardError, SystemStackError
  abort "Unsafe or invalid manifest in #{name}. See docs/runbooks/sealed-secrets.md for credentials and docs/runbooks/platform-security.md for RBAC."
end

if ARGV == ["--rendered"]
  text = STDIN.read
  check_stream("rendered resources", text)
  STDOUT.write(text)
else
  ARGV.each do |file|
    next unless File.file?(file) && file.match?(/\.(?:ya?ml|json)\z/i)
    # Helm templates are checked after expansion.
    next if file.match?(%r{\Aapplications/[^/]+/templates/})
    check_stream(file, File.read(file))
  end
end
