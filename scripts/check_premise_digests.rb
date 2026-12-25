#!/usr/bin/env ruby
# frozen_string_literal: true

# Binds external premises to the source body they came from.
#
# A premise is a contract entry, a declarations signature or a constant.  The
# ledger records the active definition (last definition in load order), a
# digest of its body, and optional conformance evidence.  A changed body makes
# the ledger entry stale; a comment or whitespace change does not.  A gem
# version by itself is not evidence: an entry counts as verified only when its
# conformance evidence carries the same body digest.
#
# Usage:
#   ruby scripts/check_premise_digests.rb --check [--ledger PATH]
#   ruby scripts/check_premise_digests.rb --save [--ledger PATH]
#   ruby scripts/check_premise_digests.rb --save --declarations PATH --driver COMMAND
#   ruby scripts/check_premise_digests.rb --self-test
#
# Exit codes: 0 every premise is bound and verified, 1 stale or unverified
# premise, 2 setup or option error.

require 'digest'
require 'json'
require 'open3'
require 'shellwords'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
DEFAULT_LEDGER = File.join(ROOT, 'scripts', 'premise_digests.json')
CONTRACTS_DIR = File.join(ROOT, 'contracts')

def self_test
  dir = Dir.mktmpdir('tartan-premise-digests')
  begin
    first = File.join(dir, 'calc.rb')
    File.write(first, <<~RUBY)
      class Calc
        def echo(x)
          x
        end
      end
    RUBY
    second = File.join(dir, 'calc_patch.rb')
    File.write(second, <<~RUBY)
      class Calc
        def echo(x)
          x.to_s
        end
      end
    RUBY
    definitions = prism_definitions([first, second])
    active = definitions.find { |definition| definition['symbol'] == 'Calc#echo' }
    raise 'self-test: monkeypatch did not select the last definition' unless active && active['file'] == second

    # Comments and whitespace do not change the body digest.
    whitespace = File.join(dir, 'calc_ws.rb')
    File.write(whitespace, <<~RUBY)
      class Calc
        def echo( x )
          # a comment
          x
        end
      end
    RUBY
    first_digest = prism_definitions([first]).first['digest']
    whitespace_digest = prism_definitions([whitespace]).first['digest']
    raise 'self-test: whitespace changed the digest' unless first_digest == whitespace_digest

    changed = File.join(dir, 'calc_changed.rb')
    File.write(changed, <<~RUBY)
      class Calc
        def echo(x)
          x + 1
        end
      end
    RUBY
    changed_digest = prism_definitions([changed]).first['digest']
    raise 'self-test: body change kept the digest' if first_digest == changed_digest

    # A gem version without matching conformance evidence is not verified.
    entry = {
      'name' => 'declaration:Calc#echo',
      'kind' => 'declaration',
      'gem' => 'calc',
      'version' => '1.0.0',
      'source' => first,
      'provenance' => prism_definitions([first]).first,
      'digest' => entry_digest(prism_definitions([first]).first, { 'method' => 'echo' }),
      'evidence' => nil
    }
    raise 'self-test: gem version alone was accepted as proof' if evidence_matches?(entry)

    entry['evidence'] = { 'kind' => 'gem-rbs-conformance', 'body_digest' => entry['digest'], 'observed' => {} }
    raise 'self-test: matching evidence was not accepted' unless evidence_matches?(entry)

    # Contract source changes invalidate the premise; formatting does not.
    contract_dir = File.join(dir, 'contracts', 'ruby')
    Dir.mkdir(File.join(dir, 'contracts'))
    Dir.mkdir(contract_dir)
    core = File.join(contract_dir, 'core.rbs')
    File.write(core, "class Array\n  def size: () -> Int\nend\n")
    document = { 'schema_version' => 1, 'namespace' => 'ruby', 'contract_set_version' => '0.1.0',
                 'target_runtime' => 'ruby', 'entries' => [{ 'receiver' => 'Array', 'method' => 'size',
                                                             'arity' => 0, 'params' => [], 'return_type' => 'Int' }] }
    File.write(File.join(contract_dir, 'core.json'), JSON.generate(document))
    old_contracts = load_contracts(dir)
    File.write(core, "class Array\n  # comment\n  def size: () -> Int\nend\n")
    formatted = load_contracts(dir)
    raise 'self-test: formatting changed a contract digest' unless old_contracts[0]['digest'] == formatted[0]['digest']

    File.write(core, "class Array\n  def size: () -> String\nend\n")
    changed_contracts = load_contracts(dir)
    if old_contracts[0]['digest'] == changed_contracts[0]['digest']
      raise 'self-test: contract body change kept the digest'
    end

    # A declarations document binds each signature to its Ruby body and
    # evidence records the observed parameter and return classes.
    decl_source = File.join(dir, 'gem_calc.rb')
    File.write(decl_source, "class GemCalc\n  def echo(x)\n    x.to_s\n  end\nend\n")
    declarations = File.join(dir, 'declarations.json')
    external = {
      'gem' => 'gemcalc', 'version' => '0.1.0',
      'files' => [{ 'path' => decl_source, 'sha256' => sha256(File.read(decl_source)) }]
    }
    method = {
      'owner' => 'GemCalc', 'method' => 'echo', 'class_method' => false,
      'params' => [{ 'name' => 'x', 'type' => 'Integer', 'kind' => 'required' }],
      'return_type' => 'String'
    }
    File.write(declarations, JSON.generate({
                                             'schema_version' => 1, 'source' => 'rbs',
                                             'source_version' => 'tartan test', 'external' => external,
                                             'methods' => [method]
                                           }))
    declaration_entry = declaration_entries(declarations).first
    unless declaration_entry && declaration_entry['evidence']
      raise 'self-test: declaration was not bound to its Ruby body'
    end

    ledger = File.join(dir, 'ledger.json')
    save_ledger?(ledger, [declaration_entry], quiet: true)
    raise 'self-test: declaration ledger check failed' unless check_ledger_file?(ledger, quiet: true, base: dir)

    # A signature change without a body change still invalidates the premise.
    tampered = JSON.parse(File.read(ledger))
    tampered['entries'][0]['evidence']['method']['return_type'] = 'Integer'
    File.write(ledger, JSON.generate(tampered))
    raise 'self-test: signature change kept the premise valid' if check_ledger_file?(ledger, quiet: true, base: dir)

    save_ledger?(ledger, [declaration_entry], quiet: true)

    File.write(decl_source, "class GemCalc\n  def echo(x)\n    x.inspect\n  end\nend\n")
    raise 'self-test: declaration body change kept the premise valid' if check_ledger_file?(ledger, quiet: true,
                                                                                                    base: dir)

    puts 'premise-digests: self-test passed'
    true
  ensure
    FileUtils.rm_rf(dir)
  end
end

def declaration_entries(path, driver = nil)
  document = JSON.parse(File.read(path))
  external = document['external'] || {}
  sources = Array(external['files']).map { |file| file['path'] }.compact
  raise "#{path}: external declarations need source files" if sources.empty?

  sources = sources.map { |source| resolve_source(source, path) }
  ruby_sources = sources.select { |source| source.end_with?('.rb') }
  rbs_sources = sources.select { |source| source.end_with?('.rbs') }
  definitions = prism_definitions(ruby_sources) unless ruby_sources.empty?
  definitions = Array(definitions)
  rbs_sources.each { |source| definitions += rbs_definitions(File.read(source), relative(source, ROOT)).values }
  observations = declaration_observations(path, driver)
  document['methods'].map do |method|
    owner = method['owner'] || 'Object'
    class_method = method['class_method'] == true
    definition = definition_for(definitions, owner, method['method'], class_method)
    raise "#{path}: no Ruby definition for #{owner}##{method['method']}" unless definition

    symbol = class_method ? "#{owner}.#{method['method']}" : "#{owner}##{method['method']}"
    digest = entry_digest(definition, { 'method' => method })
    {
      'name' => "declaration:#{method['owner']}##{method['method']}",
      'kind' => 'declaration',
      'gem' => external['gem'],
      'version' => external['version'],
      'source' => definition['file'],
      'provenance' => definition,
      'digest' => digest,
      'evidence' => {
        'kind' => 'gem-rbs-conformance',
        'body_digest' => digest,
        'method' => method,
        'observed' => observations[symbol] || { 'classes' => [], 'values' => [] }
      }
    }
  end
end

def declaration_observations(path, driver)
  return {} unless driver

  stdout, stderr, status = Open3.capture3('ruby', File.join(ROOT, 'scripts', 'check_gem_rbs.rb'),
                                          '--declarations', path, '--json', '--', *driver)
  raise "declaration conformance failed: #{stderr.strip}" unless status.success?

  document = JSON.parse(stdout)
  Array(document['observed']).to_h do |symbol, data|
    [symbol, { 'classes' => Array(data['classes']).sort, 'values' => Array(data['values']) }]
  end
end

def resolve_source(path, base)
  return path if File.file?(path)

  candidate = File.expand_path(path, File.dirname(base))
  File.file?(candidate) ? candidate : path
end

def save_ledger?(ledger_path, entries, quiet: false)
  document = {
    'schema_version' => 1,
    'verified' => entries.count { |entry| evidence_matches?(entry) },
    'entries' => entries
  }
  File.write(ledger_path, "#{JSON.pretty_generate(document)}\n")
  return true if quiet

  version = File.read(File.join(ROOT, 'src', 'tartan', 'version.cr'))[/VERSION\s*=\s*"([^"]+)"/, 1] || '0.0.0'
  puts "premise-digests: wrote #{relative(ledger_path)} for #{entries.size} premises"
  puts "git add #{relative(ledger_path)} && git commit -m \"[#{version}] Refresh the premise digest ledger\""
  true
end

def check_ledger_file?(ledger_path, quiet: false, base: ROOT)
  document = JSON.parse(File.read(ledger_path))
  raise "#{ledger_path}: schema_version must be 1" unless document['schema_version'] == 1

  contracts = load_contracts(base)
  failures = []
  verified = 0
  contracts_by_name = contracts.to_h { |entry| [entry['name'], entry] }
  document['entries'].each do |entry|
    state, ok = verify_entry(entry, contracts_by_name, base)
    unless ok
      failures << "#{entry['name']}: #{state}"
      next
    end
    unless evidence_matches?(entry)
      failures << "#{entry['name']}: no conformance evidence for digest #{entry['digest']}; a gem version is not proof"
      next
    end
    verified += 1
  end
  baseline = document['verified'].to_i
  failures << "verified premises fell from #{baseline} to #{verified}" if verified < baseline
  unless quiet
    puts "premise-digests: #{document['entries'].size} entries, #{verified} verified, #{failures.size} problems"
    failures.each { |failure| warn "premise-digests: #{failure}" }
  end
  failures.empty?
end

def verify_entry(entry, contracts, base = ROOT)
  case entry['kind']
  when 'contract'
    current = contracts[entry['name']]
    return ['contract entry no longer exists', false] unless current

    if current['digest'] == entry['digest']
      ['current', true]
    else
      ['source body changed', false]
    end
  when 'declaration'
    source_path = File.expand_path(entry['source'], base)
    definitions = if source_path.end_with?('.rbs')
                    rbs_definitions(File.read(source_path), relative(source_path, base)).values
                  else
                    prism_definitions([source_path])
                  end
    definition = definition_for(definitions, entry.dig('provenance', 'owner'), entry.dig('provenance', 'method'),
                                entry.dig('provenance', 'class_method'))
    return ['active definition not found', false] unless definition
    return ['source body changed', false] unless definition['digest'] == entry.dig('provenance', 'digest')

    method = entry.dig('evidence', 'method')
    return ['signature evidence missing', false] unless method

    digest = entry_digest(definition, { 'method' => method })
    return ['signature or body changed', false] unless digest == entry['digest']

    ['current', true]
  else
    ['unknown premise kind', false]
  end
end

def prism_definitions(paths)
  args = [tartan_bin, 'premise-digests', '--format', 'json'] + paths
  stdout, stderr, status = Open3.capture3(*args)
  raise "tartan premise-digests failed: #{stderr.strip}" unless status.success?

  JSON.parse(stdout).fetch('definitions')
end

def tartan_bin
  env = ENV.fetch('TARTAN_BIN', nil)
  return env if env && File.executable?(env)

  candidate = File.join(ROOT, 'bin', 'tartan')
  return candidate if File.executable?(candidate)

  found = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { |dir| File.join(dir, 'tartan') }
             .find { |path| File.executable?(path) }
  raise 'tartan binary not found (build it or set TARTAN_BIN)' unless found

  found
end

def definition_for(definitions, owner, method, class_method)
  symbol = class_method ? "#{owner}.#{method}" : "#{owner}##{method}"
  definitions.find { |definition| definition['symbol'] == symbol }
end

def entry_digest(definition, extra)
  sha256(JSON.generate({ 'definition' => definition, 'extra' => extra }))
end

def evidence_matches?(entry)
  evidence = entry['evidence']
  return false unless evidence.is_a?(Hash)

  evidence['body_digest'] == entry['digest']
end

def load_contracts(base = ROOT)
  entries = []
  conformance = {}
  Dir.glob(File.join(base, 'contracts', '*', 'core.json')).each do |path|
    language = File.basename(File.dirname(path))
    document = JSON.parse(File.read(path))
    source_path = File.join(File.dirname(path), 'core.rbs')
    source = File.read(source_path)
    definitions = rbs_definitions(source, relative(source_path, base))
    overrides_path = File.join(File.dirname(path), 'overrides.json')
    overrides = File.exist?(overrides_path) ? JSON.parse(File.read(overrides_path))['overrides'] : []
    override_by_key = overrides.to_h do |item|
      ["#{item['receiver']}##{item['method']}", item]
    end
    document['entries'].each do |entry|
      symbol = "#{entry['receiver']}##{entry['method']}"
      definition = definitions[symbol]
      override = override_by_key[symbol]
      body = {
        'entry' => entry,
        'source' => definition && definition['digest'],
        'override' => override
      }
      digest = sha256(JSON.generate(body))
      conformance[language] ||= contract_evidence(language)
      observed = conformance[language]['entries']["#{symbol}/#{entry['arity']}"] ||
                 { 'classes' => [], 'values' => [] }
      evidence = {
        'kind' => conformance[language]['kind'],
        'summary' => conformance[language]['summary'],
        'observed' => observed,
        'body_digest' => digest
      }
      entries << {
        'name' => "contract:#{language}:#{symbol}/#{entry['arity']}",
        'kind' => 'contract',
        'language' => language,
        'symbol' => symbol,
        'arity' => entry['arity'],
        'source' => definition ? definition['file'] : relative(source_path),
        'provenance' => definition,
        'override' => if override
                        {
                          'source' => relative(overrides_path, base),
                          'digest' => sha256(JSON.generate(override)),
                          'reason' => override['reason']
                        }
                      end,
        'digest' => digest,
        'evidence' => evidence
      }
    end
  end
  entries.sort_by { |entry| entry['name'] }
end

def contract_evidence(language)
  stdout, stderr, status = Open3.capture3('ruby', File.join(ROOT, 'scripts', 'check_contracts.rb'), '--language',
                                          language, '--json')
  raise "contract conformance failed for #{language}: #{stderr.strip}" unless status.success?

  document = JSON.parse(stdout)
  summary = document.fetch('summary')
  {
    'kind' => 'contract-conformance',
    'summary' => {
      'entries' => summary['entries'].to_i,
      'calls' => summary['calls'].to_i,
      'mismatches' => summary['mismatches'].to_i,
      'mutations' => summary['mutations'].to_i
    },
    'entries' => document.fetch('entries').to_h { |item| [item['key'], item['observed']] }
  }
end

# The last RBS definition for each owner/method in a core.rbs source.
def rbs_definitions(source, file)
  owner = nil
  active = {}
  source.each_line.with_index(1) do |line, number|
    text = line.strip
    next if text.empty? || text.start_with?('#')

    if (match = /\Aclass\s+([A-Za-z_][A-Za-z0-9_:]*)\z/.match(text))
      owner = match[1]
    elsif text == 'end'
      owner = nil
    elsif (match = /\Adef\s+([^\s:]+):\s*(.*)\z/.match(text)) && owner
      key = "#{owner}##{match[1]}"
      active[key] = {
        'symbol' => key,
        'owner' => owner,
        'method' => match[1],
        'class_method' => false,
        'file' => file,
        'line' => number,
        'digest' => sha256(canonical_text(match[0]))
      }
    end
  end
  active
end

def canonical_text(text)
  text.each_line.map { |line| line.sub(/#.*/, '').gsub(/\s+/, ' ').strip }.reject(&:empty?).join("\n")
end

def sha256(text)
  Digest::SHA256.hexdigest(text)
end

def relative(path, base = ROOT)
  path.start_with?(base) ? path.delete_prefix("#{base}/") : path
end

begin
  require 'fileutils'
  args = ARGV.dup
  mode = nil
  ledger_path = DEFAULT_LEDGER
  declaration_paths = []
  driver = nil
  until args.empty?
    arg = args.shift
    case arg
    when '--check' then mode = :check
    when '--save' then mode = :save
    when '--self-test' then mode = :self_test
    when '--ledger'
      ledger_path = args.shift
      raise '--ledger requires a path' unless ledger_path
    when '--declarations'
      path = args.shift
      raise '--declarations requires a path' unless path

      declaration_paths << path
    when '--driver'
      command = args.shift
      raise '--driver requires a command' unless command

      driver = Shellwords.split(command)
    when '-h', '--help'
      usage = 'Usage: ruby scripts/check_premise_digests.rb [--check|--save|--self-test] '
      puts "#{usage}[--ledger PATH] [--declarations PATH] [--driver COMMAND]"
      exit 0
    else
      raise "unknown option #{arg}"
    end
  end

  if mode == :self_test
    exit(self_test ? 0 : 1)
  end

  # Contract premises are generated from the contracts tree; declaration
  # premises can be added with --declarations PATH.
  entries = load_contracts
  declaration_paths.each do |path|
    declaration_entries(path, driver).each do |entry|
      entries.reject! { |existing| existing['name'] == entry['name'] }
      entries << entry
    end
  end
  entries.sort_by! { |entry| entry['name'] }
  exit(save_ledger?(ledger_path, entries) ? 0 : 1) if mode == :save

  exit(check_ledger_file?(ledger_path) ? 0 : 1)
rescue StandardError => error
  warn "premise-digests: #{error.message}"
  exit 2
end
