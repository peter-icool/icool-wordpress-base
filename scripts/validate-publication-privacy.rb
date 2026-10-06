#!/usr/bin/env ruby
# frozen_string_literal: true

require 'yaml'

root = File.expand_path('..', __dir__)
workflow_path, dockerfile_path = ARGV
workflow_path ||= File.join(root, '.github/workflows/publish.yml')
dockerfile_path ||= File.join(root, 'Dockerfile')
workflow = YAML.safe_load(File.read(workflow_path), aliases: false)

def require_privacy(condition, message)
  abort "Publication privacy: #{message}" unless condition
end

require_privacy(File.read(workflow_path).include?('/icool-wordpress-base-public"'), 'publication must target the public replacement package')

build_count = 0
workflow.fetch('jobs').each_value do |job|
  job.fetch('steps').each do |step|
    action = step.fetch('uses', '').split('@').first.to_s
    require_privacy(!action.start_with?('actions/attest'), 'GitHub attestations can expose source identity')
    next unless action == 'docker/build-push-action'

    build_count += 1
    options = step.fetch('with')
    require_privacy(options['provenance'] == false, 'build provenance must be explicitly disabled')
    require_privacy(options['sbom'] == true, 'SBOM must remain enabled')
    require_privacy(!options.key?('attests'), 'additional attestations require privacy review')
    env = step.fetch('env', {})
    require_privacy(env['BUILDX_GIT_INFO'] == 'false', 'Git source information must be disabled')
    require_privacy(env['BUILDX_GIT_LABELS'] == 'false', 'Git labels must be disabled')
    require_privacy(env['BUILDX_METADATA_PROVENANCE'] == 'disabled', 'metadata provenance must be disabled')
    inputs = options.values.join("\n")
    require_privacy(!inputs.match?(/SOURCE_URL|github\.(?:repository|sha|event)|org\.opencontainers\.image\.(?:source|revision|authors)/),
                    'build inputs must not inject private source or identity metadata')
  end
end
require_privacy(build_count.positive?, 'no image build found')
dockerfile = File.read(dockerfile_path).lines.reject { |line| line.lstrip.start_with?('#') }.join
require_privacy(!dockerfile.match?(/SOURCE_URL|org\.opencontainers\.image\.(?:source|revision|authors)/),
                'Dockerfile must not embed source or author metadata')
puts 'Publication privacy checks passed'
