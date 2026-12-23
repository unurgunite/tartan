#!/usr/bin/env ruby
# frozen_string_literal: true

# Keeps the workflow supply chain pinned: every third-party action is pinned to
# a commit SHA, the Lean setup verifies the pinned toolchain and keys its cache
# on the toolchain and manifest, and every workflow and action file parses.
# Run with --self-test to exercise the refusal cases on temporary fixtures.

require 'fileutils'
require 'find'
require 'tmpdir'
require 'open3'
require 'yaml'

ROOT = File.expand_path('..', __dir__)
WORKFLOW_DIR = File.join(ROOT, '.github', 'workflows')
ACTION_DIR = File.join(ROOT, '.github', 'actions')
LEAN_SETUP = File.join(ACTION_DIR, 'lean-setup', 'action.yml')
USES_PATTERN = /^\s*(?:-\s*)?uses:\s*(\S+)/

def self_test
  good_setup = <<~YAML
    name: Set up Lean
    runs:
      using: composite
      steps:
        - run: |
            cat lean-toolchain
            ./scripts/install_lean.sh
            hashFiles('lean-toolchain', 'lean/lean-toolchain', 'lean/lake-manifest.json')
            Lean (version 4.36.0,
            lake build
            lake lint
  YAML
  good_install = <<~SH
    sha256sum .lean-toolchain.sha256
    grep -q "Lean (version $version,"
  SH
  checks = (1..4).map { |index| "#{'a' * 64}  lean-4.36.0-os#{index}.tar.zst" }
  good_checks = "#{checks.join("\n")}\n"
  good_ci = <<~YAML
    jobs:
      lean:
        steps:
          - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
          - uses: ./.github/actions/lean-setup
            with:
              build: true
              lint: true
  YAML
  Dir.mktmpdir do |dir|
    write_fixture(dir, { 'ci.yml' => good_ci }, { 'lean-setup/action.yml' => good_setup })
    FileUtils.mkdir_p(File.join(dir, 'scripts'))
    File.write(File.join(dir, 'scripts', 'install_lean.sh'), good_install)
    File.write(File.join(dir, '.lean-toolchain.sha256'), good_checks)
    failures = run_checks(dir)
    raise "clean fixture failed: #{failures.join('; ')}" unless failures.empty?

    unpinned = good_ci.gsub('actions/checkout@11d5960a326750d5838078e36cf38b85af677262', 'actions/checkout@v4')
    write_fixture(dir, { 'ci.yml' => unpinned }, {})
    failures = run_checks(dir)
    raise 'unpinned action was not caught' unless failures.any? { |f| f.include?('without a 40-character commit SHA') }

    stripped = good_setup.sub('Lean (version', 'Lean')
    write_fixture(dir, { 'ci.yml' => good_ci }, { 'lean-setup/action.yml' => stripped })
    failures = run_checks(dir)
    raise 'toolchain version check was not caught' unless failures.any? { |f| f.include?('checks Lean (version ...)') }

    lean_action = good_ci.sub('uses: ./.github/actions/lean-setup', 'uses: leanprover/lean-action@v1')
    write_fixture(dir, { 'ci.yml' => lean_action }, {})
    failures = run_checks(dir)
    raise 'unpinned lean-action was not caught' unless failures.any? do |f|
      f.include?('still references leanprover/lean-action')
    end

    write_fixture(dir, { 'ci.yml' => "jobs: [unclosed\n" }, {})
    failures = run_checks(dir)
    raise 'invalid YAML was not caught' unless failures.any? { |f| f.include?('does not parse') }
  end
  puts 'check_workflows self-test: clean and refusal cases passed'
end

def write_fixture(dir, workflows, actions)
  workflows.each do |name, body|
    path = File.join(dir, '.github', 'workflows', name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end
  actions.each do |name, body|
    path = File.join(dir, '.github', 'actions', name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end
end

def run_checks(root)
  parse_failures(root) + pin_failures(root) + lean_setup_failures(root)
end

def parse_failures(root)
  failures = []
  workflow_files(root).each do |path|
    YAML.load_file(path)
  rescue StandardError => error
    failures << "#{path.delete_prefix("#{root}/")} does not parse: #{error.message}"
  end
  failures
end

def pin_failures(root)
  failures = []
  workflow_files(root).each do |path|
    relative = path.delete_prefix("#{root}/")
    File.readlines(path).each_with_index do |line, index|
      match = line.match(USES_PATTERN)
      next unless match

      ref = match[1]
      next if local_action?(ref)
      next if pinned_ref?(ref)

      failures << "#{relative}:#{index + 1} uses #{ref} without a 40-character commit SHA"
    end
  end
  failures
end

def workflow_files(root)
  files = []
  [File.join(root, '.github', 'workflows'), File.join(root, '.github', 'actions')].each do |dir|
    next unless Dir.exist?(dir)

    Dir.glob(File.join(dir, '**', '*.yml')).each { |path| files << path }
    Dir.glob(File.join(dir, '**', '*.yaml')).each { |path| files << path }
  end
  files
end

def local_action?(ref)
  ref.start_with?('./')
end

def pinned_ref?(ref)
  ref.split('@', 2).last.to_s.match?(/\A[0-9a-f]{40}\z/)
end

def lean_setup_failures(root)
  failures = []
  setup_path = File.join(root, '.github', 'actions', 'lean-setup', 'action.yml')
  unless File.file?(setup_path)
    failures << '.github/actions/lean-setup/action.yml is missing'
    return failures
  end
  setup = File.read(setup_path)
  install_path = File.join(root, 'scripts', 'install_lean.sh')
  install = File.file?(install_path) ? File.read(install_path) : ''
  failures << 'scripts/install_lean.sh is missing' if install.empty?
  unless setup.include?('./scripts/install_lean.sh')
    failures << '.github/actions/lean-setup/action.yml does not run install_lean.sh'
  end
  unless install.include?('sha256') && install.include?('.lean-toolchain.sha256')
    failures << 'install_lean.sh does not verify a sha256 checksum'
  end
  failures << 'install_lean.sh does not verify the Lean version' unless install.include?('Lean (version $version,')
  checks = if File.file?(File.join(root,
                                   '.lean-toolchain.sha256'))
             File.read(File.join(root, '.lean-toolchain.sha256'))
           else
             ''
           end
  if checks.lines.grep(/^[0-9a-f]{64}\s+lean-\d/).size < 4
    failures << '.lean-toolchain.sha256 does not cover the pinned Lean releases'
  end
  {
    'reads lean-toolchain' => 'lean-toolchain',
    'checks Lean (version ...)' => 'Lean (version ',
    'keys the cache on lean-toolchain' => "hashFiles('lean-toolchain'",
    'keys the cache on lake-manifest.json' => 'lean/lake-manifest.json',
    'runs lake build' => 'lake build',
    'runs lake lint' => 'lake lint'
  }.each do |label, needle|
    failures << ".github/actions/lean-setup/action.yml does not #{label}" unless setup.include?(needle)
  end
  ci_path = File.join(root, '.github', 'workflows', 'ci.yml')
  ci = File.file?(ci_path) ? File.read(ci_path) : ''
  failures << 'ci.yml does not use the local Lean setup action' unless ci.include?('uses: ./.github/actions/lean-setup')
  failures << 'ci.yml still references leanprover/lean-action' if ci.include?('leanprover/lean-action')
  unless ci.include?('lint: true') && ci.include?('build: true')
    failures << 'ci.yml does not ask the Lean setup action to build and lint'
  end
  failures
end

if ARGV.include?('--self-test')
  self_test
  exit 0
end
if ARGV.any?
  warn "check_workflows.rb: unknown option #{ARGV.first}"
  exit 2
end

failures = run_checks(ROOT)
unless failures.empty?
  failures.each { |failure| warn "check_workflows.rb: #{failure}" }
  exit 1
end
puts "check_workflows.rb: #{workflow_files(ROOT).size} workflow files pinned and parsed"
