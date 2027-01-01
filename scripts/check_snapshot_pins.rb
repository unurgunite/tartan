#!/usr/bin/env ruby
# frozen_string_literal: true

# Checks that the external project snapshots quoted in STEEP.md and TRUST.md
# still match their pinned commits and versions.
#
# The projects (docscribe, arfi) are private working trees and are not fetched
# into CI. --check verifies that every pinned commit and version appears in
# each document that cites the snapshot, and, when the tree is present on this
# machine, that its HEAD still matches the pinned commit. A missing tree is
# skipped, so CI stays green without the private checkouts while a local run
# fails when a snapshot silently moves. Exit codes: 0 pins match, 1 drift,
# 2 setup error.

require 'json'
require 'open3'

ROOT = File.expand_path('..', __dir__)
PINS = File.expand_path('snapshot_pins.json', __dir__)
SCHEMA_VERSION = 1

def main(argv)
  options = { check: false, self_test: false, json: false }
  argv.each do |argument|
    case argument
    when '--check' then options[:check] = true
    when '--self-test' then options[:self_test] = true
    when '--json' then options[:json] = true
    when '-h', '--help'
      puts 'usage: ruby scripts/check_snapshot_pins.rb [--check] [--json] [--self-test]'
      return 0
    else
      warn "snapshot_pins: unknown option #{argument}"
      return 2
    end
  end
  return self_test if options[:self_test]

  check(options)
end

def self_test
  Dir.mktmpdir('snapshot-pins-self-test') do |dir|
    pins = File.join(dir, 'pins.json')
    doc = File.join(dir, 'DOC.md')
    File.write(doc, "Measured on project abc1234, version 1.2.3.\n")
    write_pins(pins, [{ 'name' => 'demo', 'path' => File.join(dir, 'missing'), 'commit' => 'abc1234',
                        'version' => '1.2.3', 'docs' => ['DOC.md'] }])
    problems = pin_problems(pins, dir, dir)
    raise "clean pins reported #{problems.inspect}" unless problems.empty?

    File.write(doc, "Measured on project abc9999, version 1.2.3.\n")
    problems = pin_problems(pins, dir, dir)
    raise 'missing commit in doc was not caught' unless problems.any? { |line| line.include?('abc1234') }

    File.write(doc, "Measured on project abc1234, version 1.2.3.\n")
    repo = File.join(dir, 'repo')
    run!('git', 'init', '-q', repo)
    File.write(File.join(repo, 'file.txt'), "one\n")
    run!('git', '-C', repo, 'add', 'file.txt')
    run!('git', '-C', repo, '-c', 'user.email=t@example.com', '-c', 'user.name=t', 'commit', '-q', '-m', 'one')
    head = run!('git', '-C', repo, 'rev-parse', '--short', 'HEAD').strip
    write_pins(pins, [{ 'name' => 'demo', 'path' => repo, 'commit' => head, 'version' => '1.2.3',
                        'docs' => ['DOC.md'] }])
    File.write(doc, "Measured on project #{head}, version 1.2.3.\n")
    raise 'matching tree reported drift' unless pin_problems(pins, dir, dir).empty?

    File.write(File.join(repo, 'file.txt'), "two\n")
    run!('git', '-C', repo, 'add', 'file.txt')
    run!('git', '-C', repo, '-c', 'user.email=t@example.com', '-c', 'user.name=t', 'commit', '-q', '-m', 'two')
    moved = pin_problems(pins, dir, dir)
    raise 'moved tree was not caught' unless moved.any? { |line| line.include?('HEAD') }
  end
  puts 'snapshot_pins self-test: document pins and tree HEAD cases passed'
  0
end

def check(options)
  begin
    document = JSON.parse(File.read(PINS))
  rescue StandardError => error
    warn "snapshot_pins: cannot read #{PINS}: #{error.message}"
    return 2
  end
  unless document.is_a?(Hash) && document['schema_version'] == SCHEMA_VERSION && document['snapshots'].is_a?(Array)
    warn "snapshot_pins: #{PINS} is not a schema_version #{SCHEMA_VERSION} pin file"
    return 2
  end
  problems = pin_problems_from(document, ROOT, Dir.home)
  if options[:json]
    puts JSON.pretty_generate({ 'pins' => document['snapshots'].map { |pin| pin['name'] }, 'problems' => problems })
  elsif problems.empty?
    puts "snapshot_pins: #{document['snapshots'].size} snapshot pins match"
  else
    problems.each { |problem| warn "snapshot_pins: #{problem}" }
  end
  problems.empty? ? 0 : 1
end

def pin_problems(pins, root, home)
  pin_problems_from(JSON.parse(File.read(pins)), root, home)
end

def pin_problems_from(document, root, home)
  problems = []
  document['snapshots'].each do |pin|
    name = pin['name'].to_s
    commit = pin['commit'].to_s
    version = pin['version'].to_s
    problems << "#{name}: missing commit or version" if commit.empty? || version.empty?
    Array(pin['docs']).each do |doc|
      path = File.expand_path(doc, root)
      unless File.file?(path)
        problems << "#{name}: document #{doc} is missing"
        next
      end
      text = File.read(path)
      problems << "#{name}: #{doc} does not mention commit #{commit}" unless text.include?(commit)
      problems << "#{name}: #{doc} does not mention version #{version}" unless text.include?(version)
    end
    problems.concat(tree_problems(pin, home))
  end
  problems
end

def tree_problems(pin, home)
  raw_path = pin['path'].to_s
  return [] if raw_path.empty?

  path = raw_path.start_with?('~') ? File.expand_path(raw_path.sub('~', home)) : File.expand_path(raw_path)
  return [] unless Dir.exist?(path)

  head, error, status = Open3.capture3('git', '-C', path, 'rev-parse', '--short', 'HEAD')
  return ["#{pin['name']}: cannot read HEAD of #{path}: #{error.strip}"] unless status.success?

  head = head.strip
  commit = pin['commit'].to_s
  return [] if head.start_with?(commit) || commit.start_with?(head)

  ["#{pin['name']}: #{path} HEAD is #{head}, pinned at #{commit}"]
end

def write_pins(path, snapshots)
  File.write(path, "#{JSON.pretty_generate({ 'schema_version' => SCHEMA_VERSION, 'snapshots' => snapshots })}\n")
end

def run!(*args)
  output, error, status = Open3.capture3(*args)
  raise "#{args.join(' ')} failed: #{error.strip}" unless status.success?

  output
end

require 'tmpdir'

exit main(ARGV)
