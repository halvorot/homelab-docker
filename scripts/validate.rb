#!/usr/bin/env ruby
# frozen_string_literal: true

require "yaml"

abort "Usage: #{$PROGRAM_NAME} [--images]" unless ARGV.empty? || ARGV == ["--images"]
Dir.chdir(File.expand_path("..", __dir__))

def validate(files, variables)
  args = files.flat_map { |file| ["-f", file] }
  mode = ARGV.first || "--quiet"
  unless system(variables, "docker", "compose", "--env-file", "/dev/null", *args, "config", mode)
    abort "Compose validation failed for #{files.first}"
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
validate(["deploy/compose.yaml"], "REPO_URL" => "https://github.com/example/homelab-docker.git")
