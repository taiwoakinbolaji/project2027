# Exercise policy and failure paths without network, credentials or test images.
require_relative "../scripts/trivy"
require "stringio"

def must_fail
  original = $stderr
  $stderr = StringIO.new
  yield
  raise "Expected a failing security check"
rescue SystemExit => error
  raise if error.success?
ensure
  $stderr = original
end

Dir.mktmpdir do |work|
  a = Assessment.new(work)
  now = Time.now.utc
  db = {"Version" => 2, "UpdatedAt" => now.iso8601}
  raise unless a.fresh?(db)
  # The normal limit must return on the day the temporary one ends.
  aged = ->(at, hours) { db.merge("UpdatedAt" => (at - hours * 3600).iso8601, "DownloadedAt" => at.iso8601) }
  ended = Assessment::TEMPORARY_UNTIL
  raise unless a.fresh?(aged.call(ended, 47), ended)
  raise if a.fresh?(aged.call(ended, 49), ended)
  raise unless a.fresh?(aged.call(ended - 1, 167), ended - 1)
  raise if a.fresh?(aged.call(ended - 1, 169), ended - 1)
  ref = YAML.safe_load(File.read("infrastructure/local/k3d-config.yaml")).fetch("image")
  a.image(ref, "node")
  must_fail { a.image(ref.split("@").first, "node") }
  entry = {"digest" => ref.split("@").last, "id" => "CVE-2026-0000", "purl" => "pkg:generic/test@1",
           "expires" => (now.to_date + 1).iso8601, "kind" => "false-positive", "status" => "approved",
           "owner" => "test", "approver" => "reviewer", "tracking" => "fixture", "risk" => "test",
           "controls" => "test", "justification" => "test", "remediation" => "test"}
  a.validate_exceptions([entry])
  must_fail { a.validate_exceptions([entry.merge("expires" => now.to_date.iso8601)]) }
  must_fail { a.validate_exceptions([entry.merge("status" => "pending")]) }
  must_fail { a.validate_exceptions([entry.merge("approver" => "test")]) }
  finding = {"VulnerabilityID" => entry["id"], "PURL" => entry["purl"], "Severity" => "CRITICAL", "FixedVersion" => "2"}
  report = {secrets: [], vulnerabilities: [finding]}
  raise unless a.blocked?(report)
  raise if a.blocked?(report.merge(managed: false))
  raise if a.blocked?(report.merge(vulnerabilities: [finding.merge("FixedVersion" => nil)]))
  raise if a.blocked?(report.merge(exceptions: [entry]))
  raise unless a.blocked?(report.merge(exceptions: [entry.merge("purl" => "pkg:generic/test@2")]))
  raise unless a.blocked?(report.merge(managed: false, secrets: [{"RuleID" => "test"}]))
  must_fail { a.publish(db) }
  must_fail { a.trivy("invalid-command") }
  def a.trivy(*)
    ""
  end
  must_fail { a.scan("fs", "source", []) }
end
puts "Trivy gate, freshness, report and exception checks passed."
