#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"
require "yaml"

abort "Usage: #{$PROGRAM_NAME} [--images]" unless ARGV.empty? || ARGV == ["--images"]
Dir.chdir(File.expand_path("..", __dir__))

def validate(files, variables)
  args = files.flat_map { |file| ["-f", file] }
  command = ["docker", "compose", "--env-file", "/dev/null", *args, "config"]
  if block_given? && ARGV.empty?
    rendered = IO.popen(variables, [*command, "--format", "json"], &:read)
    abort "Could not render #{files.first}" unless $?.success?
    yield JSON.parse(rendered)
  elsif !system(variables, *command, ARGV.first || "--quiet")
    abort "Compose validation failed for #{files.first}"
  end
end

def validate_controller(files, variables, targets)
  validate(files, variables) do |config|
    service = config.fetch("services").fetch("doco-cd")
    unless service.fetch("image").match?(/:\d+\.\d+\.\d+@sha256:[0-9a-f]{64}\z/)
      abort "Pin the self-update image by version and digest"
    end
    abort "Controller needs a health check" unless service.dig("healthcheck", "test")
    unless %w[always unless-stopped on-failure].include?(service["restart"])
      abort "Controller needs a restart policy"
    end
    env = service.fetch("environment")
    polls = YAML.safe_load(env.fetch("POLL_CONFIG"))
    abort "Unexpected poll targets" unless polls.map { |poll| poll.fetch("target") }.sort == targets
    polls.each do |poll|
      unless poll.fetch("url") == variables.fetch("REPO_URL") && poll.fetch("reference") == "main"
        abort "Each poll must track the same repository on main"
      end
    end
    enabled = targets.include?("controller")
    abort "Wrong self-update mode" unless env.fetch("SELF_UPDATE_ENABLED") == enabled.to_s
    abort "Wrong controller project" unless config.fetch("name") == "homelab-controller"
    data = config.fetch("volumes").fetch("data")
    unless data.fetch("external") && data.fetch("name") == "homelab-controller_data"
      abort "Reuse the existing controller data volume"
    end
  end
end

production = YAML.safe_load(File.read(".doco-cd.production.yml"))
probe = YAML.safe_load(File.read(".doco-cd.probe.yml"))
unless production.fetch("external_secrets_paths") == probe.fetch("external_secrets_paths")
  abort "The probe and production must use the same Bitwarden project"
end

files = production.fetch("compose_files")
abort "Load docker-compose.yml first for root-relative mounts" unless files.first == "docker-compose.yml"
missing = Dir["apps/*/compose.yaml"] - files
abort "Missing from production: #{missing.join(', ')}" unless missing.empty?

# Read key names only. Compose checks required keys without loading a production dotenv.
keys = File.read(".env.example").scan(/^([A-Z][A-Z0-9_]*)=/).flatten
validate(files, keys.to_h { |key| [key, "validation-placeholder"] })
validate(probe.fetch("compose_files"), "DOCO_PROBE" => "validation")

# The host and Git checkout must describe the same controller and persistent data.
controller = YAML.safe_load(File.read(".doco-cd.controller.yml"))
project = controller.fetch("name")
abort "Keep the installed Compose project identity" unless project == "homelab-controller"
controller_files = controller.fetch("compose_files").map do |file|
  File.join(controller.fetch("working_dir"), file)
end
abort "Unexpected controller Compose file" unless controller_files == ["deploy/compose.yaml"]
abort "Controller cannot be part of production" unless (files & controller_files).empty?

variables = controller.fetch("environment")
validate_controller(controller_files, variables, %w[controller production])
validate_controller(controller_files + ["deploy/probe.override.yaml"], variables, ["probe"]) if ARGV.empty?
