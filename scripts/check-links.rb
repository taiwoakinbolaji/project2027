# Check relative links and heading anchors in Markdown, plus the repository
# documents named by alerts, scripts and Make. External URLs are not contacted.
DOCUMENT = %r{(?:README|AGENTS|docs/[\w/-]+)\.md(?:#[\w-]+)?}

files = IO.popen(%w[git ls-files -z --cached --others --exclude-standard], &:read).split("\0").select { |f| File.file?(f) }
markdown, others = files.partition { |f| f.end_with?(".md") }

# Headings inside fenced examples are not anchors. Repeats receive a suffix.
prose = markdown.to_h do |file|
  fenced = false
  [file, File.readlines(file, encoding: "UTF-8").map { |line|
    marker = line.start_with?("```")
    fenced = !fenced if marker
    fenced || marker ? "\n" : line
  }]
end
anchors = prose.transform_values do |lines|
  seen = Hash.new(0)
  lines.grep(/\A#+ /).map do |line|
    title = line.sub(/\A#+ /, "").gsub(/[`*]/, "").gsub(/\[([^\]]*)\]\([^)]*\)/, '\1')
    slug = title.downcase.gsub(/[^\p{Alnum}_\- ]/, "").strip.tr(" ", "-")
    repeat = seen[slug]
    seen[slug] += 1
    repeat.zero? ? slug : "#{slug}-#{repeat}"
  end
end

errors, count = [], 0
check = lambda do |source, number, path, anchor|
  count += 1
  if !File.exist?(path)
    errors << "#{source}:#{number}: missing #{path}"
  elsif anchor && anchors.key?(path) && !anchors[path].include?(anchor)
    errors << "#{source}:#{number}: no heading ##{anchor} in #{path}"
  end
end

prose.each do |file, lines|
  lines.each.with_index(1) do |line, number|
    line.scan(/\]\(([^)\s]+)\)/).flatten.each do |target|
      next if target.match?(/\A[a-z][a-z+.-]*:/i)
      path, anchor = target.split("#", 2)
      full = path.empty? ? file : File.expand_path(path, File.dirname(file)).delete_prefix("#{Dir.pwd}/")
      check.call(file, number, full, anchor)
    end
  end
end
others.each do |file|
  File.readlines(file, encoding: "UTF-8").each.with_index(1) do |line, number|
    next unless line.valid_encoding?
    line.scan(DOCUMENT) { |target| check.call(file, number, *target.split("#", 2).values_at(0, 1)) }
  end
end

abort "#{errors.join("\n")}\nFix #{errors.size} broken documentation references." unless errors.empty?
puts "#{count} documentation references passed."
