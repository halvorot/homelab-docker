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

def validate_caddy(service)
  labels = service.fetch("labels")
  ignored = YAML.safe_load(labels.fetch("cd.doco.deployment.recreate.ignore"))
  unless ignored == { "bindMounts" => ["/etc/caddy/Caddyfile"] }
    abort "Only the Caddyfile mount should bypass recreation"
  end
  signal = labels.fetch("cd.doco.deployment.recreate.ignore.signal")
  abort "Use SIGUSR1 to reload Caddy" unless signal == "SIGUSR1"
  command = service.fetch("command")
  abort "Do not watch Caddyfile in production" if command.include?("--watch") || command.include?("-w")

  unless system("bash", "scripts/validate-caddy.sh", service.fetch("image"), signal, *command)
    abort "Caddy validation or reload smoke test failed"
  end
end

def validate_controller(files, variables)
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
    targets = polls.map { |poll| poll.fetch("target") }.sort
    abort "Expected controller and production polls" unless targets == %w[controller production]
    polls.each do |poll|
      unless poll.fetch("url") == variables.fetch("REPO_URL") && poll.fetch("reference") == "main"
        abort "Each poll must track the same repository on main"
      end
    end
    abort "Enable controller self-updates" unless env.fetch("SELF_UPDATE_ENABLED") == "true"
    abort "Wrong controller project" unless config.fetch("name") == "homelab-controller"
    data = config.fetch("volumes").fetch("data")
    unless data.fetch("external") && data.fetch("name") == "homelab-controller_data"
      abort "Mount homelab-controller_data as an external volume"
    end
  end
end

production = YAML.safe_load(File.read(".doco-cd.production.yml"))
files = production.fetch("compose_files")
abort "Load docker-compose.yml first for root-relative mounts" unless files.first == "docker-compose.yml"
missing = Dir["apps/*/compose.yaml"] - files
abort "Missing from production: #{missing.join(', ')}" unless missing.empty?

# Read key names only. Compose checks required keys without loading a production dotenv.
keys = File.read(".env.example").scan(/^([A-Z][A-Z0-9_]*)=/).flatten
validate(files, keys.to_h { |key| [key, "validation-placeholder"] }) do |config|
  validate_caddy(config.fetch("services").fetch("caddy"))
end

# The host and Git checkout must describe the same controller and persistent data.
controller = YAML.safe_load(File.read(".doco-cd.controller.yml"))
project = controller.fetch("name")
abort "Expected controller project homelab-controller" unless project == "homelab-controller"
controller_files = controller.fetch("compose_files").map do |file|
  File.join(controller.fetch("working_dir"), file)
end
abort "Unexpected controller Compose file" unless controller_files == ["deploy/compose.yaml"]
abort "Controller cannot be part of production" unless (files & controller_files).empty?

validate_controller(controller_files, controller.fetch("environment"))
