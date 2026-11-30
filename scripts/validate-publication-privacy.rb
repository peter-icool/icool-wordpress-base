#!/usr/bin/env ruby
# frozen_string_literal: true

require 'yaml'

root = ARGV.fetch(0, File.expand_path('..', __dir__))

def require_privacy(condition, message)
  abort "Publication privacy: #{message}" unless condition
end

dockerfile = File.readlines(File.join(root, 'Dockerfile')).reject { |line| line.lstrip.start_with?('#') }.join
require_privacy(!dockerfile.match?(/SOURCE_URL|org\.opencontainers\.image\.(?:source|revision|authors)/),
                'Dockerfile must not embed source or author metadata')

Dir.glob(File.join(root, '.github/workflows/*.{yml,yaml}')).sort.each do |path|
  name = File.basename(path)
  require_privacy(!name.match?(/\Apublish\.ya?ml\z/), "#{name} must be removed from this source-only repository")
  workflow = YAML.safe_load(File.read(path), aliases: false)
  jobs = workflow.fetch('jobs').values

  ([workflow] + jobs).each do |scope|
    permissions = scope.fetch('permissions', {})
    require_privacy(permissions != 'write-all' && !(permissions.is_a?(Hash) && permissions['packages'] == 'write'),
                    "#{name} must not grant package write access")
  end

  jobs.flat_map { |job| job.fetch('steps', []) }.each do |step|
    action = step.fetch('uses', '').split('@').first.to_s
    require_privacy(!action.start_with?('actions/attest'), "#{name} must not create build attestations")

    command = step.fetch('run', '')
    require_privacy(!command.match?(/\bdocker\s+(?:(?:image|manifest)\s+)?push\b|\bdocker\s+buildx\s+imagetools\s+create\b|--push\b/),
                    "#{name} must not push images")

    next unless action == 'docker/build-push-action'

    options = step.fetch('with', {})
    outputs = options.fetch('outputs', '').to_s
    require_privacy([nil, false, 'false'].include?(options['push']) && !outputs.match?(/\btype=registry\b|\bpush=true\b/),
                    "#{name} must not push images")
    require_privacy(!options.key?('attests') && !options.values.join("\n").match?(/SOURCE_URL|github\.(?:repository|sha|event)|org\.opencontainers\.image\.(?:source|revision|authors)/),
                    "#{name} must not add source identity or attestation metadata")
  end
end

puts 'Publication privacy checks passed'
