#!/usr/bin/env ruby
# frozen_string_literal: true

require 'yaml'
require 'tmpdir'
require 'open3'
require 'fileutils'

root = File.expand_path('..', __dir__)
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
end

puts "Privacy regression checks passed (positive + #{checks.size} rejection cases)"
