#!/bin/bash
# Sourced by each validator in this folder. Validators never contact a cluster.
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/../common.sh"
cd "$ROOT" || exit 1
require_tools ruby jq
shopt -s nullglob
version=$(kubernetes_version)
schemas=https://raw.githubusercontent.com/yannh/kubernetes-json-schema/d1c4696e4196b30341bd6831f1eaead0585ce936

validate_resources() {
  kubeconform -strict -summary -verbose -kubernetes-version "$version" \
    -schema-location "$schemas/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json" "$@"
}

manifest_array() {
  ruby -ryaml -rjson -e 'puts JSON.generate(YAML.load_stream(STDIN.read))'
}

# The scanner owns this private scratch directory and its cleanup.
scan_render() {
  if [[ -n "${SCAN_RENDER_DIR:-}" ]]; then
    cat >"$SCAN_RENDER_DIR/${1//\//-}.yaml"
  fi
}

# Close typed CRD objects for Kubeconform. Only extract the kinds we use.
# Usage: crd_schemas OUTPUT_DIR kind...
crd_schemas() {
  ruby -ryaml -rjson -e '
      def strict(schema)
        if schema["properties"] && !schema["x-kubernetes-preserve-unknown-fields"]
          schema["additionalProperties"] = false unless schema.key?("additionalProperties")
          schema["properties"].each_value { |field| strict(field) }
        end
        strict(schema["items"]) if schema["items"]
      end
      YAML.load_stream(STDIN.read).each do |doc|
        next unless doc && doc["kind"] == "CustomResourceDefinition"
        crd = doc.fetch("spec")
        crd.fetch("versions").select { |v| v["served"] }.each do |v|
          schema = v.fetch("schema").fetch("openAPIV3Schema")
          strict(schema)
          kind = crd.fetch("names").fetch("kind").downcase
          next unless ARGV.drop(1).include?(kind)
          File.write("#{ARGV[0]}/#{kind}-#{v.fetch("name")}.json", JSON.generate(schema))
        end
      end
    ' "$@"
}

# Use the same archive for manual CRD bootstrap and offline schema checks.
fetch_sealed_chart() {
  local app release digest
  app=$(yaml_json environments/local/applications/sealed-secrets.yaml)
  release=$(jq -er '.spec.sources[0].targetRevision | select(test("^[0-9]+[.][0-9]+[.][0-9]+$"))' <<<"$app")
  digest=$(jq -er '.metadata.annotations["project2027.dev/chart-sha256"] | select(test("^[a-f0-9]{64}$"))' <<<"$app")
  curl -fsSL --retry 3 -o "$1" \
    "https://github.com/bitnami/sealed-secrets/releases/download/helm-v$release/sealed-secrets-$release.tgz"
  echo "$digest  $1" | shasum -a 256 -c - >&2
}
