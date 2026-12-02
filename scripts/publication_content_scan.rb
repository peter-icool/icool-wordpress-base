#!/usr/bin/env ruby
# frozen_string_literal: true

# Scans the files that are exported to the public source repository for
# private identifiers: the private repository slug, workstation paths, email
# addresses, credential formats, non-local IP addresses, GitHub Actions
# expressions and hostnames outside the expected infrastructure. Findings are
# reported as file, line and category only; matched values are never printed.
#
# The private identifiers this file looks for are assembled from fragments so
# that the scanner itself contains none of them and is scanned like any other
# exported file.
#
# Known site domains are never written in this file, because it is exported
# too. They are read from the file named by ICOOL_SITE_DOMAINS_FILE, which must
# live outside every repository: one domain per line, blank lines and lines
# starting with # ignored. Without the variable no site-domain check runs.
#
# Standalone usage: ruby scripts/publication_content_scan.rb <directory>
# Library usage:    require_relative 'publication_content_scan'; PublicationContentScan.findings(dir)
module PublicationContentScan
  PRIVATE_REPOSITORY = ['wordpress', 'platform'].join('-')
  PRIVATE_TERMS = [
    [Regexp.new("\\b#{Regexp.escape(PRIVATE_REPOSITORY)}\\b", Regexp::IGNORECASE), 'private repository reference'],
    [Regexp.new("(?<![\\w./-])/(?:#{%w[Us ers].join}|#{%w[Vol umes].join})/[^\\s'\"`]+"), 'workstation path'],
    [/\$\{\{\s*(?:secrets|github)\./, 'GitHub Actions expression']
  ].freeze

  SITE_DOMAINS_ENV = 'ICOOL_SITE_DOMAINS_FILE'
  SITE_DOMAIN_ENTRY = /\A(?:[a-z0-9-]+\.)+[a-z0-9-]{2,}\z/.freeze

  SECRET_FORMATS = [
    [/-----BEGIN [A-Z ]*PRIVATE KEY-----/, 'private key block'],
    [/\bAKIA[0-9A-Z]{16}\b/, 'AWS access key'],
    [/\bgh[pousr]_[A-Za-z0-9]{36}\b/, 'GitHub token'],
    [/\bgithub_pat_[A-Za-z0-9_]{22,}\b/, 'GitHub fine-grained token'],
    [/\bAIza[0-9A-Za-z_-]{35}\b/, 'Google API key'],
    [/\bxox[abpr]-[0-9A-Za-z-]{10,}\b/, 'Slack token'],
    [/\bsk_(?:live|test)_[0-9A-Za-z]{16,}\b/, 'Stripe key'],
    [/\beyJ[A-Za-z0-9_-]{20,}\.eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{10,}\b/, 'JSON Web Token']
  ].freeze

  EMAIL = /[A-Za-z0-9._%+-]+@(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}\b/.freeze
  ALLOWED_EMAIL_DOMAINS = /\A(?:(?:[a-z0-9-]+\.)*example\.(?:com|net|org)|(?:[a-z0-9-]+\.)+(?:invalid|test|localhost))\z/i.freeze

  IPV4 = /\b(?:(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\.){3}(?:25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])\b/.freeze
  ALLOWED_IPV4 = /\A(?:127\.|0\.0\.0\.0\z|192\.0\.2\.|198\.51\.100\.|203\.0\.113\.)/.freeze

  # Any dotted name whose last label is a two-letter country code, a common
  # generic TLD or a private-network suffix is treated as a hostname.
  HOSTNAME = /(?<![\w.-])(?:[a-z0-9-]+\.)+(?:[a-z]{2}|com|net|org|info|biz|name|pro|mobi|asia|tel|xyz|online|site|store|shop|cloud|tech|dev|app|page|web|host|space|live|news|blog|digital|icu|top|vip|club|wiki|zone|internal|intranet|corp|home|lan|local|localdomain)(?![\w-])/i.freeze
  # Two-letter labels that are file extensions in this tree, not country codes.
  FILE_EXTENSION_LABELS = %w[sh md so gz xz rb py js ts cs go pl db].freeze
  # Exact infrastructure hosts the exported files may reference; no wildcard
  # platform domains, so customer deployments on shared domains are rejected.
  ALLOWED_HOSTS = %w[
    github.com api.github.com raw.githubusercontent.com objects.githubusercontent.com ghcr.io
    wordpress.org api.wordpress.org downloads.wordpress.org developer.wordpress.org
    hub.docker.com docker.io registry-1.docker.io
    php.net pecl.php.net www.php.net getcomposer.org packagist.org repo.packagist.org
    deb.debian.org security.debian.org nginx.org redis.io mariadb.org
  ].freeze
  ALLOWED_HOST_PATTERN = /\A(?:[a-z0-9-]+\.)*example\.(?:com|net|org)\z/i.freeze

  module_function

  # Runtime files that exported text may name without shipping them.
  KNOWN_FILE_NAMES = %w[docker-entrypoint.sh smoke.sh].freeze

  # A name ending in a two-letter file-extension label is exempt only when a
  # file with that basename exists in the export (or is a known runtime file).
  # No surrounding-text heuristics: in every other case it is a hostname.
  def allowed_host?(host, file_names = [])
    host = host.downcase
    return true if ALLOWED_HOSTS.include?(host) || host.match?(ALLOWED_HOST_PATTERN)

    label = host.split('.').last
    return false unless FILE_EXTENSION_LABELS.include?(label) && label.length == 2

    file_names.include?(host) || KNOWN_FILE_NAMES.include?(host)
  end

  # Reads the site-domain list once. A configured list that cannot be read or
  # holds a malformed entry stops the scan instead of silently checking less.
  # Errors name the line number only, never the entry or the list path.
  def site_domains
    @site_domains ||= begin
      path = ENV[SITE_DOMAINS_ENV].to_s
      if path.empty?
        []
      else
        unless File.file?(path) && File.readable?(path)
          raise ArgumentError, "#{SITE_DOMAINS_ENV} must name a readable file"
        end

        domains = []
        begin
          File.foreach(path, encoding: 'UTF-8').with_index(1) do |line, number|
            entry = line.scrub.strip.downcase
            next if entry.empty? || entry.start_with?('#')
            unless entry.match?(SITE_DOMAIN_ENTRY)
              raise ArgumentError, "#{SITE_DOMAINS_ENV} line #{number} is not a domain name"
            end

            domains << entry
          end
        rescue SystemCallError, IOError
          # The system message carries the list path, which may itself name a site.
          raise ArgumentError, "#{SITE_DOMAINS_ENV} could not be read"
        end
        raise ArgumentError, "#{SITE_DOMAINS_ENV} lists no domains" if domains.empty?

        domains.uniq.freeze
      end
    end
  end

  def site_domain_summary
    count = site_domains.size
    count.zero? ? "no site-domain list, #{SITE_DOMAINS_ENV} is not set" : "#{count} site domains checked"
  end

  def text_file?(path)
    return false unless File.file?(path)

    sample = File.binread(path, 8192) || ''
    !sample.include?("\0")
  end

  def files(dir)
    raise ArgumentError, "export target must be a readable directory: #{dir}" unless File.directory?(dir) && File.readable?(dir)

    Dir.glob('**/*', File::FNM_DOTMATCH, base: dir)
       .reject { |rel| rel.split('/').include?('.git') || rel.end_with?('/.', '/..') || rel == '.' }
       .map { |rel| File.join(dir, rel) }
       .select { |path| text_file?(path) }
       .sort
  end

  def line_findings(line, file_names = [])
    found = []
    PRIVATE_TERMS.each { |pattern, label| found << label if line.match?(pattern) }
    lowered = line.downcase
    found << 'site domain' if site_domains.any? { |domain| lowered.include?(domain) }
    SECRET_FORMATS.each { |pattern, label| found << "credential format: #{label}" if line.match?(pattern) }
    emails = line.scan(EMAIL)
    found << 'email address' if emails.any? { |email| !email.split('@').last.match?(ALLOWED_EMAIL_DOMAINS) }
    found << 'non-local IP address' if line.scan(IPV4).any? { |ip| !ip.match?(ALLOWED_IPV4) }
    found << 'unexpected hostname' if line.scan(HOSTNAME).any? { |host| !allowed_host?(host, file_names) }
    found.uniq
  end

  def findings(dir)
    site_domains
    results = []
    paths = files(dir)
    file_names = paths.map { |path| File.basename(path).downcase }.uniq
    paths.each do |path|
      File.foreach(path, encoding: 'UTF-8').with_index(1) do |line, number|
        line_findings(line.scrub, file_names).each { |finding| results << "#{path}:#{number}: #{finding}" }
      end
    end
    results
  end
end

if $PROGRAM_NAME == __FILE__
  dir = ARGV.fetch(0) { abort 'usage: publication_content_scan.rb <directory>' }
  begin
    problems = PublicationContentScan.findings(dir)
  rescue ArgumentError => e
    abort "Publication privacy: #{e.message}"
  end
  abort(['Publication privacy: exported content contains private identifiers', *problems].join("\n")) unless problems.empty?
  puts "Publication content scan passed (#{PublicationContentScan.files(dir).size} files; #{PublicationContentScan.site_domain_summary})"
end
