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
USES_PATTERN = /^\s*(?:-\s*)?uses:\s*(\S+)/.freeze
SETUP_NEEDLES = {
  'reads lean-toolchain' => 'lean-toolchain',
  'checks Lean (version ...)' => 'Lean (version ',
  'keys the cache on lean-toolchain' => "hashFiles('lean-toolchain'",
  'keys the cache on lake-manifest.json' => 'lean/lake-manifest.json',
  'runs lake build' => 'lake build',
  'runs lake lint' => 'lake lint'
}.freeze
SELF_TEST_SETUP = <<~YAML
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
SELF_TEST_INSTALL = <<~SH
  sha256sum .lean-toolchain.sha256
  grep -q "Lean (version $version,"
SH
SELF_TEST_CI = <<~YAML
  jobs:
    lean:
      steps:
        - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
        - uses: ./.github/actions/lean-setup
          with:
            build: true
            lint: true
YAML

define_method(:workflow_files, lambda do |root|
  files = []
  [File.join(root, '.github', 'workflows'), File.join(root, '.github', 'actions')].each do |dir|
    next unless Dir.exist?(dir)

    Dir.glob(File.join(dir, '**', '*.yml')).sort.each { |path| files << path }
    Dir.glob(File.join(dir, '**', '*.yaml')).sort.each { |path| files << path }
  end
  files
end)

define_method(:parse_failures, lambda do |root|
  failures = []
  workflow_files(root).each do |path|
    YAML.load_file(path)
  rescue StandardError => e
    failures << "#{path.delete_prefix("#{root}/")} does not parse: #{e.message}"
  end
  failures
end)

define_method(:local_action?, lambda do |ref|
  ref.start_with?('./')
end)

define_method(:pinned_ref?, lambda do |ref|
  ref.split('@', 2).last.to_s.match?(/\A[0-9a-f]{40}\z/)
end)

define_method(:uses_ref, lambda do |line|
  match = line.match(USES_PATTERN)
  match && match[1]
end)

define_method(:file_pin_failures, lambda do |root, path|
  relative = path.delete_prefix("#{root}/")
  failures = []
  File.readlines(path).each_with_index do |line, index|
    ref = uses_ref(line)
    next if ref.nil? || local_action?(ref) || pinned_ref?(ref)

    failures << "#{relative}:#{index + 1} uses #{ref} without a 40-character commit SHA"
  end
  failures
end)

define_method(:pin_failures, lambda do |root|
  failures = []
  workflow_files(root).each { |path| failures.concat(file_pin_failures(root, path)) }
  failures
end)

define_method(:install_content_failures, lambda do |install|
  failures = []
  unless install.include?('sha256') && install.include?('.lean-toolchain.sha256')
    failures << 'install_lean.sh does not verify a sha256 checksum'
  end
  failures << 'install_lean.sh does not verify the Lean version' unless install.include?('Lean (version $version,')
  failures
end)

define_method(:install_failures, lambda do |root, setup|
  install_path = File.join(root, 'scripts', 'install_lean.sh')
  install = File.file?(install_path) ? File.read(install_path) : ''
  failures = []
  failures << 'scripts/install_lean.sh is missing' if install.empty?
  unless setup.include?('./scripts/install_lean.sh')
    failures << '.github/actions/lean-setup/action.yml does not run install_lean.sh'
  end
  failures + install_content_failures(install)
end)

define_method(:checksum_failures, lambda do |root|
  path = File.join(root, '.lean-toolchain.sha256')
  checks = File.file?(path) ? File.read(path) : ''
  return [] if checks.lines.grep(/^[0-9a-f]{64}\s+lean-\d/).size >= 4

  ['.lean-toolchain.sha256 does not cover the pinned Lean releases']
end)

define_method(:setup_needle_failures, lambda do |setup|
  failures = []
  SETUP_NEEDLES.each do |label, needle|
    failures << ".github/actions/lean-setup/action.yml does not #{label}" unless setup.include?(needle)
  end
  failures
end)

define_method(:ci_setup_failures, lambda do |root|
  ci_path = File.join(root, '.github', 'workflows', 'ci.yml')
  ci = File.file?(ci_path) ? File.read(ci_path) : ''
  failures = []
  failures << 'ci.yml does not use the local Lean setup action' unless ci.include?('uses: ./.github/actions/lean-setup')
  failures << 'ci.yml still references leanprover/lean-action' if ci.include?('leanprover/lean-action')
  unless ci.include?('lint: true') && ci.include?('build: true')
    failures << 'ci.yml does not ask the Lean setup action to build and lint'
  end
  failures
end)

define_method(:lean_setup_failures, lambda do |root|
  setup_path = File.join(root, '.github', 'actions', 'lean-setup', 'action.yml')
  return ['.github/actions/lean-setup/action.yml is missing'] unless File.file?(setup_path)

  setup = File.read(setup_path)
  install_failures(root, setup) + checksum_failures(root) + setup_needle_failures(setup) + ci_setup_failures(root)
end)

define_method(:run_checks, lambda do |root|
  parse_failures(root) + pin_failures(root) + lean_setup_failures(root)
end)

define_method(:write_fixture, lambda do |dir, workflows, actions|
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
end)

define_method(:self_test_checks, lambda do
  lines = (1..4).map { |index| "#{'a' * 64}  lean-4.36.0-os#{index}.tar.zst" }
  "#{lines.join("\n")}\n"
end)

define_method(:write_self_test_fixture, lambda do |dir|
  write_fixture(dir, { 'ci.yml' => SELF_TEST_CI }, { 'lean-setup/action.yml' => SELF_TEST_SETUP })
  FileUtils.mkdir_p(File.join(dir, 'scripts'))
  File.write(File.join(dir, 'scripts', 'install_lean.sh'), SELF_TEST_INSTALL)
  File.write(File.join(dir, '.lean-toolchain.sha256'), self_test_checks)
end)

define_method(:expect_clean, lambda do |dir|
  failures = run_checks(dir)
  return if failures.empty?

  raise "clean fixture failed: #{failures.join('; ')}"
end)

define_method(:expect_failure, lambda do |dir, message, needle|
  failures = run_checks(dir)
  return if failures.any? { |failure| failure.include?(needle) }

  raise message
end)

define_method(:check_unpinned_action, lambda do |dir|
  ci = SELF_TEST_CI.sub('actions/checkout@11d5960a326750d5838078e36cf38b85af677262',
                        'actions/checkout@v4')
  write_fixture(dir, { 'ci.yml' => ci }, {})
  expect_failure(dir, 'unpinned action was not caught', 'without a 40-character commit SHA')
end)

define_method(:check_toolchain_version, lambda do |dir|
  write_fixture(dir, { 'ci.yml' => SELF_TEST_CI },
                { 'lean-setup/action.yml' => SELF_TEST_SETUP.sub('Lean (version', 'Lean') })
  expect_failure(dir, 'toolchain version check was not caught', 'checks Lean (version ...)')
end)

define_method(:check_lean_action_ref, lambda do |dir|
  ci = SELF_TEST_CI.sub('uses: ./.github/actions/lean-setup', 'uses: leanprover/lean-action@v1')
  write_fixture(dir, { 'ci.yml' => ci }, {})
  expect_failure(dir, 'unpinned lean-action was not caught', 'still references leanprover/lean-action')
end)

define_method(:check_invalid_yaml, lambda do |dir|
  write_fixture(dir, { 'ci.yml' => "jobs: [unclosed\n" }, {})
  expect_failure(dir, 'invalid YAML was not caught', 'does not parse')
end)

define_method(:self_test, lambda do
  Dir.mktmpdir do |dir|
    write_self_test_fixture(dir)
    expect_clean(dir)
    check_unpinned_action(dir)
    check_toolchain_version(dir)
    check_lean_action_ref(dir)
    check_invalid_yaml(dir)
  end
  puts 'check_workflows self-test: clean and refusal cases passed'
end)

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
