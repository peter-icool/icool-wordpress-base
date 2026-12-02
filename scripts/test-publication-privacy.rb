#!/usr/bin/env ruby
# frozen_string_literal: true

require 'yaml'
require 'tmpdir'
require 'open3'
require 'fileutils'

root = File.expand_path('..', __dir__)
# The operator's own site-domain list must not influence the fixtures below.
domains_env = 'ICOOL_SITE_DOMAINS_FILE'
ENV.delete(domains_env)
runner = File.join(root, 'scripts/validate-publication-privacy.rb')
ci = File.read(File.join(root, '.github/workflows/ci.yml'))
dockerfile = File.read(File.join(root, 'Dockerfile'))
checks = {
  'publishing workflow' => ['must be removed', ->(dir, _) { File.write(File.join(dir, 'publish.yml'), ci) }],
  'package write permission' => ['package write access', ->(_, job) { job['permissions'] = { 'packages' => 'write' } }],
  'image push action' => ['must not push images', ->(_, job) { job['steps'] << { 'uses' => 'docker/build-push-action@v7', 'with' => { 'push' => true } } }],
  'registry exporter' => ['must not push images', ->(_, job) { job['steps'] << { 'uses' => 'docker/build-push-action@v7', 'with' => { 'outputs' => 'type=registry' } } }],
  'shell push' => ['must not push images', ->(_, job) { job['steps'] << { 'run' => 'docker image push fixture' } }],
  'attestation' => ['must not create build attestations', ->(_, job) { job['steps'] << { 'uses' => 'actions/attest@v4' } }],
  'author label' => ['must not embed source or author metadata', ->(dir, _) { File.write(File.join(dir, '../../Dockerfile'), dockerfile + "\nLABEL org.opencontainers.image.authors=fixture\n") }]
}

Dir.mktmpdir('icool-privacy-test') do |dir|
  workflows = File.join(dir, '.github/workflows')
  FileUtils.mkdir_p(workflows)
  ci_path = File.join(workflows, 'ci.yml')
  dockerfile_path = File.join(dir, 'Dockerfile')
  File.write(ci_path, ci)
  File.write(dockerfile_path, dockerfile)
  # File names the workflow and Dockerfile mention are exempt from the
  # hostname rule only when the files exist, as they do in the repository.
  %w[scripts/lint.sh tests/integration.sh startup.sh docker-entrypoint-compat.sh healthcheck.sh].each do |name|
    FileUtils.mkdir_p(File.dirname(File.join(dir, name)))
    File.write(File.join(dir, name), "#!/bin/sh\n")
  end

  _, err, status = Open3.capture3('ruby', runner, dir)
  abort "Positive privacy check failed: #{err}" unless status.success?

  checks.each do |name, (message, mutate)|
    workflow = YAML.safe_load(ci, aliases: false)
    mutate.call(workflows, workflow.fetch('jobs').fetch('lint'))
    File.write(ci_path, YAML.dump(workflow))
    _, err, status = Open3.capture3('ruby', runner, dir)
    abort "Privacy regression not rejected: #{name}" if status.success? || !err.include?(message)
    File.write(dockerfile_path, dockerfile)
    FileUtils.rm_f(File.join(workflows, 'publish.yml'))
  end
  File.write(ci_path, ci)

  # Content fixtures are assembled from fragments so this file itself never
  # contains a private identifier.
  token = "#{'ghp_'}#{'A' * 36}"
  fixture = File.join(dir, 'fixture.conf')
  content_checks = {
    'private repository reference' => "FROM ghcr.io/owner/#{'wordpress-' + 'platform'}:fixture\n",
    'workstation path' => "COPY #{'/Users'}/someone/project/file /tmp/file\n",
    'email address' => "MAINTAINER fixture@#{'gmail'}.com\n",
    'credential format' => "token=#{token}\n",
    'non-local IP address' => "upstream { server #{'10.1'}.2.3:9000; }\n",
    'unexpected hostname' => "server_name www.#{'customer-site'}.tw;\n"
  }
  content_checks.each do |name, content|
    File.write(fixture, content)
    out, err, status = Open3.capture3('ruby', runner, dir)
    abort "Privacy content regression not rejected: #{name}" if status.success? || !err.include?(name)
    abort "Credential value leaked into diagnostics: #{name}" if (out + err).include?(token)
  end

  # Site domains come from a list outside the repository; its entries and
  # path must never appear in the output.
  site_domain = "#{'fixture-' + 'shop'}.#{'agency'}"
  list = File.join(dir, '..', "#{File.basename(dir)}-#{site_domain}.txt")
  File.write(list, "# fixture list\n\n#{site_domain}\n")
  File.write(fixture, "server_name www.#{site_domain};\n")
  out, _, status = Open3.capture3('ruby', runner, dir)
  abort 'Missing site-domain list not announced' unless status.success? && out.include?("#{domains_env} is not set")
  out, err, status = Open3.capture3({ domains_env => list }, 'ruby', runner, dir)
  abort 'Listed site domain was not rejected' if status.success? || !err.include?('site domain')
  abort 'Site domain leaked into diagnostics' if (out + err).include?(site_domain)
  FileUtils.rm_f(fixture)
  out, err, status = Open3.capture3({ domains_env => list }, 'ruby', runner, dir)
  abort "Clean content rejected with a site-domain list: #{err}" unless status.success? && out.include?('1 site domains checked')
  File.write(list, "not a #{site_domain} entry\n")
  out, err, status = Open3.capture3({ domains_env => list }, 'ruby', runner, dir)
  abort 'Malformed site-domain list accepted' if status.success? || !err.include?('line 1')
  abort 'Site-domain list entry leaked into diagnostics' if (out + err).include?(site_domain)
  FileUtils.rm_f(list)
  _, err, status = Open3.capture3({ domains_env => list }, 'ruby', runner, dir)
  abort 'Missing site-domain list accepted' if status.success? || !err.include?('readable file')
end

puts "Privacy regression checks passed (positive + #{checks.size} workflow and 11 content cases)"
