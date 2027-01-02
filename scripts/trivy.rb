# Run through make validate-security after verifying the executable.
require "date"
require "fileutils"
require "json"
require "open3"
require "time"
require "tmpdir"
require "yaml"

class Assessment
  CACHE = File.expand_path(".local/trivy-cache")
  REPORT = ".local/security.json"
  LEVELS = %w[CRITICAL HIGH MEDIUM LOW UNKNOWN].freeze
  PLATFORM = "linux/arm64"
  MAX_AGE_HOURS = 48
  # Temporary: Trivy stopped publishing its database on 31 December 2026, see
  # https://github.com/aquasecurity/trivy-db/issues/731. The normal limit
  # returns by itself. Revert this change once publishing resumes.
  TEMPORARY_AGE_HOURS = 168
  TEMPORARY_UNTIL = Time.utc(2027, 1, 8)
  PIN = %r{\A(docker\.io|quay\.io|registry\.k8s\.io|ghcr\.io|ecr-public\.aws\.com)/[a-z0-9./_-]+(:[\w.-]+)?@(sha256:[a-f0-9]{64})\z}

  def initialize(work)
    @work = work
    @env = {"PATH" => ENV.fetch("PATH"), "HOME" => work, "TMPDIR" => work}
    @images = {}
    @reports = []
  end

  def trivy(mode, *args)
    # No inherited registry auth, cloud credentials, DB overrides or local policies.
    output, log, status = Open3.capture3(@env, File.expand_path(".local/trivy"), mode,
      "--config=", "--disable-telemetry", "--skip-version-check", "--cache-dir", CACHE,
      *args, unsetenv_others: true, chdir: @work)
    # With no policy cache Trivy logs its intentional embedded-check fallback as ERROR.
    errors = log.lines.grep(/\t(ERROR|FATAL)\t/).reject do |line|
      mode == "config" && line.include?("[misconfig] Falling back to embedded checks")
    end
    unless status.success? && errors.empty?
      reason = log.match?(/429|TOOMANYREQUESTS|rate exceeded/i) ? "registry rate limit" : "check registry, disk and cache"
      abort "Trivy #{mode} failed (#{reason}). Diagnostics withheld to protect scan inputs."
    end
    output
  end

  def database
    trivy("image", "--download-db-only", "--no-progress",
      "--db-repository", "ghcr.io/aquasecurity/trivy-db:2",
      "--db-repository", "mirror.gcr.io/aquasec/trivy-db:2")
    db = JSON.parse(File.read("#{CACHE}/db/metadata.json"))
    abort "Invalid or stale Trivy database (#{max_age_hours}h maximum)" unless fresh?(db) && File.size?("#{CACHE}/db/trivy.db")
    db.slice("Version", "UpdatedAt", "NextUpdate", "DownloadedAt")
  end

  def max_age_hours(now = Time.now)
    now < TEMPORARY_UNTIL ? TEMPORARY_AGE_HOURS : MAX_AGE_HOURS
  end

  def fresh?(db, now = Time.now, hours = max_age_hours(now))
    age = now - Time.iso8601(db.fetch("UpdatedAt"))
    db["Version"] == 2 && age.between?(-300, hours * 3600)
  end

  def image(ref, owner, managed = true)
    match = PIN.match(ref)
    abort "Expected a public digest pin in #{owner}" unless match
    digest = match[3]
    item = @images[digest] ||= {ref: ref, owners: [], managed: false}
    item[:owners] |= [owner]
    item[:managed] ||= managed
  end

  def inventory(dir)
    observed = YAML.safe_load(File.read("infrastructure/local/system-images.yaml"))
    expected = %w[coredns helm k3d-proxy k3d-tools lb local-path-provisioner metrics-server traefik]
    abort "Incomplete system inventory" unless (expected - observed.keys).empty?
    observed.each { |owner, ref| image(ref, owner, false) }
    image(YAML.safe_load(File.read("infrastructure/local/k3d-config.yaml")).fetch("image"), "k3s")
    sources = Dir["#{dir}/*.yaml"] + Dir["tests/kubernetes/*.{yaml,yml}"]
    sources.each do |path|
      YAML.parse_stream(File.read(path)).children.each do |doc|
        stream = YAML::Nodes::Stream.new
        stream.children << doc
        obj = YAML.safe_load(stream.to_yaml, permitted_classes: [Symbol], aliases: true)
        next unless obj.is_a?(Hash)
        owner = "#{File.basename(path)}:#{obj["kind"]}/#{obj.dig("metadata", "name")}"
        spec = obj["spec"] || {}
        image(spec.fetch("image"), owner) if %w[Prometheus Alertmanager].include?(obj["kind"])
        pod = spec.dig("jobTemplate", "spec", "template", "spec") || spec.dig("template", "spec") || spec
        %w[initContainers containers ephemeralContainers].each do |key|
          pod.fetch(key, []).each do |c|
            image(c.fetch("image"), "#{owner}/#{c["name"]}")
            c.fetch("args", []).grep(/\A--prometheus-config-reloader=/).each do |arg|
              image(arg.split("=", 2).last, "#{owner}/config-reloader")
            end
          end
        end
      end
    end
  end

  def scan(mode, target, args, ignore = "")
    raw = JSON.parse(trivy(mode, "--format", "json", "--ignorefile=#{ignore}", *args, target))
    abort "Invalid report structure" unless raw.is_a?(Hash) && raw.fetch("Results", []).is_a?(Array)
    @version ||= raw.dig("Trivy", "Version")
    type = mode == "image" ? "container_image" : "filesystem"
    abort "Unexpected Trivy report" unless raw["SchemaVersion"] == 2 && raw["ArtifactType"] == type &&
      raw["ArtifactName"] == target && @version && raw.dig("Trivy", "Version") == @version
    results = raw.fetch("Results", [])
    report = {vulnerabilities: [], misconfigurations: [], secrets: [], targets: results.size}
    if mode == "image"
      meta = raw.fetch("Metadata")
      platform = meta.fetch("ImageConfig").values_at("os", "architecture").join("/")
      digest = target.split("@").last
      abort "Wrong platform or digest" unless platform == PLATFORM &&
        meta.fetch("RepoDigests").any? { |id| id.end_with?("@#{digest}") } &&
        meta.fetch("ImageID").match?(/\Asha256:[0-9a-f]{64}\z/)
      report.merge!(platform: platform, config: meta.fetch("ImageID"), os: meta["OS"]&.slice("Family", "Name", "EOSL"))
    end
    results.each do |r|
      r.fetch("Vulnerabilities", []).each do |v|
        report[:vulnerabilities] << v.slice("VulnerabilityID", "PkgName", "InstalledVersion", "FixedVersion",
          "Status", "Severity", "SeveritySource", "CweIDs").merge("PURL" => v.dig("PkgIdentifier", "PURL"),
          "source" => v.dig("DataSource", "ID"), "type" => r["Type"], "target" => r["Target"])
      end
      r.fetch("Misconfigurations", []).each do |m|
        report[:misconfigurations] << m.slice("ID", "Title", "Severity").merge(
          "target" => r["Target"], "line" => m.dig("CauseMetadata", "StartLine"))
      end
      r.fetch("Secrets", []).each { |s| report[:secrets] << s.slice("RuleID", "Severity", "StartLine") }
    end
    if mode == "config"
      paths = results.map { |r| r.fetch("Target") }
      required = target == "renders" ? Dir["#{@work}/renders/*.yaml"].map { |p| File.basename(p) } : ["applications/nginx/deployment.yaml"]
      abort "Missing configuration results" unless (required - paths).empty? && results.any? { |r| r.dig("MisconfSummary", "Successes").to_i > 0 }
    end
    report
  rescue JSON::ParserError, KeyError
    abort "Missing or invalid Trivy #{mode} report"
  end

  # No standing exceptions. A reviewed record is scoped to one digest, CVE and
  # exact versioned package. Never apply ignores to the complete report.
  def exceptions
    path = "environments/local/trivy-exceptions.json"
    return [] unless File.exist?(path)
    validate_exceptions(JSON.parse(File.read(path)))
  end

  def validate_exceptions(records)
    abort "Expected a list of exceptions" unless records.is_a?(Array)
    records.each do |e|
      fields = %w[id digest purl kind justification risk controls owner approver tracking expires remediation]
      abort "Incomplete or unapproved exception" unless fields.all? { |field| !e.fetch(field).strip.empty? } &&
        e["status"] == "approved" && e["owner"].strip.downcase != e["approver"].strip.downcase && %w[false-positive accepted-risk].include?(e["kind"]) &&
        @images.fetch(e["digest"])[:managed] && e["id"].match?(/\ACVE-\d{4}-\d+\z/) &&
        e["purl"].match?(/\Apkg:[^*]+@[^*]+\z/) && e["expires"].match?(/\A\d{4}-\d{2}-\d{2}\z/) &&
        Date.iso8601(e["expires"]) > Time.now.utc.to_date
    end
    records
  end

  def gate_image(report, digest, target, args)
    records = @exceptions.select { |e| e["digest"] == digest }
    return if records.empty?
    rules = records.map do |e|
      abort "Review obsolete exception" unless report[:vulnerabilities].any? do |v|
        e["id"] == v["VulnerabilityID"] && e["purl"] == v["PURL"]
      end
      {"id" => e["id"], "purls" => [e["purl"]], "expired_at" => Date.iso8601(e["expires"]), "statement" => e["tracking"]}
    end
    file = "#{@work}/gate.yaml"
    File.write(file, YAML.dump("vulnerabilities" => rules))
    filtered = scan("image", target, args, file)[:vulnerabilities]
    expected = report[:vulnerabilities].reject do |v|
      records.any? { |e| e["id"] == v["VulnerabilityID"] && e["purl"] == v["PURL"] }
    end
    abort "Unexpected exception scope" unless filtered == expected && expected.size < report[:vulnerabilities].size
    report[:exceptions] = records.map { |e| e.slice("id", "purl", "tracking", "expires") }
  end

  def blocked?(report)
    return true unless report[:secrets].empty?
    report.fetch(:managed, true) && report[:vulnerabilities].any? do |v|
      v.fetch("Severity") == "CRITICAL" && !v["FixedVersion"].to_s.empty? &&
        report.fetch(:exceptions, []).none? { |e| e["id"] == v.fetch("VulnerabilityID") && e["purl"] == v["PURL"] }
    end
  end

  def publish(db)
    abort "Database expired during assessment" unless fresh?(db)
    abort "Incomplete image results" unless @reports.size == 3 + @images.size
    blocked = @reports.select { |r| blocked?(r) }
    summary = ["Trivy #{@version} | DB #{db["UpdatedAt"]} | #{@images.size} #{PLATFORM} images"]
    [:vulnerabilities, :misconfigurations, :secrets].each do |key|
      findings = @reports.flat_map { |r| r[key] }
      counts = findings.group_by { |f| f.fetch("Severity") }
      abort "Invalid severity" unless (counts.keys - LEVELS).empty?
      line = "#{key}: " + LEVELS.map { |level| "#{level} #{counts.fetch(level, []).size}" }.join(", ")
      line += ", fix available #{findings.count { |v| !v["FixedVersion"].to_s.empty? }}" if key == :vulnerabilities
      summary << line
    end
    unless fresh?(db, Time.now, MAX_AGE_HOURS)
      summary << "WARNING: database older than #{MAX_AGE_HOURS}h. Newer vulnerabilities are not covered."
    end
    summary << "Blocked targets: #{blocked.size}"
    File.write(REPORT, JSON.generate(version: @version, database: db, created: Time.now.utc.iso8601,
      blocked: blocked.map { |r| r[:ref] }, reports: @reports))
    abort "Missing sanitised report" unless File.size?(REPORT)
    puts summary, "Sanitised report: #{REPORT}"
    File.open(ENV["GITHUB_STEP_SUMMARY"], "a") { |f| f.puts summary.join("\n\n") } if ENV["GITHUB_STEP_SUMMARY"]
    abort "Investigate image secrets or fixable critical findings in #{REPORT}" unless blocked.empty?
  end

  def run
    FileUtils.rm_f(REPORT)
    renders = "#{@work}/renders"
    Dir.mkdir(renders)
    abort "Manifest validation failed" unless system({"SCAN_RENDER_DIR" => renders}, "make", "validate-manifests")
    required = %w[security-events argocd monitoring loki alloy tempo sealed-secrets cert-manager kustomize-applications-nginx kustomize-tests-kubernetes-storage-basics]
    abort "Missing security render" unless required.all? { |name| File.size?("#{renders}/#{name}.yaml") }
    inventory(renders)
    @exceptions = exceptions
    copy_source
    assess
  end

  def copy_source
    files, status = Open3.capture2("git", "ls-files", "-z", "--cached", "--others", "--exclude-standard")
    abort "Cannot enumerate scan inputs" unless status.success?
    files.split("\0").each do |path|
      next unless File.file?(path) && !File.symlink?(path)
      dest = "#{@work}/source/#{path}"
      FileUtils.mkdir_p(File.dirname(dest))
      FileUtils.copy_file(path, dest)
    end
  end

  def assess
    db = database
    puts "Scanning repository and validated manifests"
    vuln = %w[--skip-db-update --no-progress --scanners vuln --offline-scan]
    @reports << scan("fs", "source", vuln).merge(ref: "dependencies")
    %w[source renders].each do |dir|
      @reports << scan("config", dir, %w[--skip-check-update]).merge(ref: dir)
    end
    args = %W[--skip-db-update --no-progress --parallel 2 --platform #{PLATFORM} --image-src remote
              --scanners vuln,secret --image-config-scanners secret --secret-config=]
    @images.each do |digest, item|
      target = item[:ref].sub(/:[^\/:@]+@/, "@")
      puts "Scanning #{target}"
      report = scan("image", target, args).merge(item)
      gate_image(report, digest, target, args)
      @reports << report
    end
    publish(db)
  end
end

if $PROGRAM_NAME == __FILE__
  File.umask(0077)
  $stdout.sync = true
  Dir.mktmpdir("project2027-trivy") { |work| Assessment.new(work).run }
end
