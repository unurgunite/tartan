# frozen_string_literal: true

# Helpers for scripts/check_cruby_corpus.rb: corpus fetch, IR/coverage parsing,
# runtime observation and the held-verdict/known-hole registries.

require 'json'
require 'open3'
require 'fileutils'
require 'tmpdir'

TAG = 'v4.0.3'
TARTAN_BIN = ENV.fetch('TARTAN_BIN', File.expand_path('../bin/tartan', __dir__))
CACHE_DIR = ENV.fetch('TARTAN_CRUBY_CACHE', File.join(Dir.home, '.cache', 'tartan', 'cruby'))
BASELINE = File.expand_path('cruby_corpus.txt', __dir__)
HELD_VERDICTS = File.expand_path('held_verdicts.txt', __dir__)
KNOWN_HOLES = File.expand_path('known_holes.txt', __dir__)
UNSUPPORTED_REASONS = %w[return_type parameter inputs load raised].freeze

# A proven type and the class CRuby has to return for it.
EXPECTED_CLASSES = {
  'int' => %w[Integer],
  'float' => %w[Float],
  'string' => %w[String],
  'bool' => %w[TrueClass FalseClass],
  'nil' => %w[NilClass],
  'symbol' => %w[Symbol]
}.freeze

# Values handed to a parameter of a primitive type.
INPUTS = {
  'int' => [1, 2, -1],
  'float' => [0.0, 1.5],
  'string' => ['text', ''],
  'bool' => [true, false],
  'nil' => [nil],
  'symbol' => [:example]
}.freeze

DRIVER = <<~RUBY
  require "json"
  relative, owner, name, class_method, args_json, mutate, root = ARGV
  args = JSON.parse(args_json)

  $LOAD_PATH.unshift(File.join(root, "lib")) unless root.to_s.empty?
  require relative

  constant = owner.to_s.empty? ? nil : Object.const_get(owner)
  receiver =
    if constant.nil?
      Object.new
    elsif class_method
      constant
    elsif constant.is_a?(Class)
      constant.new
    else
      Class.new { include constant }.new
    end

  receiver.define_singleton_method(name.to_sym) { |*_args| Object.new } if mutate == "1"

  begin
    result = receiver.__send__(name.to_sym, *args)
    puts JSON.generate({ "ok" => true, "class" => result.class.name, "inspect" => result.inspect[0, 80] })
  rescue StandardError => error
    puts JSON.generate({ "ok" => false, "error" => error.class.name, "message" => error.message.to_s[0, 80] })
  end
RUBY

define_method(:tartan, lambda do |args|
  stdout, stderr, status = Open3.capture3(TARTAN_BIN, *args)
  [stdout, stderr, status.exitstatus]
end)

define_method(:fetch_corpus, lambda do |tag|
  root = File.join(CACHE_DIR, "ruby-#{tag.delete_prefix('v')}")
  return root if Dir.exist?(File.join(root, 'lib'))

  FileUtils.mkdir_p(CACHE_DIR)
  warn "cruby_corpus: fetching ruby #{tag} into #{root}"
  Dir.mktmpdir('tartan-cruby-fetch') { |dir| unpack_corpus_into(tag, dir, root) }
  root
end)

define_method(:unpack_corpus_into, lambda do |tag, dir, root|
  tarball = File.join(dir, 'ruby.tar.gz')
  download_corpus(tag, tarball)
  unpack_tarball(tarball, dir)
  unpacked = unpacked_directory(dir)
  FileUtils.mv(File.join(dir, unpacked), root)
end)

define_method(:download_corpus, lambda do |tag, tarball|
  url = "https://codeload.github.com/ruby/ruby/tar.gz/refs/tags/#{tag}"
  _, error, status = Open3.capture3('curl', '-fsSL', '-o', tarball, url)
  raise "cruby_corpus: cannot download #{url}: #{error.strip}" unless status.success?
end)

define_method(:unpack_tarball, lambda do |tarball, dir|
  _, error, status = Open3.capture3('tar', '-xzf', tarball, '-C', dir)
  raise "cruby_corpus: cannot unpack #{tarball}: #{error.strip}" unless status.success?
end)

define_method(:unpacked_directory, lambda do |dir|
  unpacked = Dir.children(dir).find { |entry| entry.start_with?('ruby-') }
  raise 'cruby_corpus: the archive has no ruby-* directory' unless unpacked

  unpacked
end)

define_method(:corpus_files, lambda do |root, limit, max_bytes|
  Dir.glob(File.join(root, 'lib', '**', '*.rb'))
     .select { |path| File.size(path) <= max_bytes }
     .sort
     .first(limit)
end)

define_method(:primitive_result, lambda do |type|
  type.is_a?(Hash) ? type['kind'] : nil
end)

# The classes CRuby may return for a proven type, or nil when it is not checkable.
define_method(:expected_classes, lambda do |type|
  kind = primitive_result(type)
  return EXPECTED_CLASSES[kind] if EXPECTED_CLASSES.key?(kind)
  return nil unless kind == 'union'

  members = (type['members'] || []).map { |member| EXPECTED_CLASSES[primitive_result(member)] }
  members.all? ? members.flatten.uniq : nil
end)

define_method(:coverage, lambda do |_root, files|
  stdout, error, = tartan(['coverage', *files, '--format', 'json'])
  start = stdout.index('{"schema_version"')
  raise "cruby_corpus: coverage produced no JSON: #{error.strip}" unless start

  JSON.parse(stdout[start..])
end)

define_method(:ir_methods, lambda do |path|
  stdout, = tartan(['ir', path, '--format', 'json'])
  start = stdout.index('[{')
  return [] unless start

  JSON.parse(stdout[start..])
rescue JSON::ParserError
  []
end)

define_method(:inputs_for, lambda do |type|
  kind = primitive_result(type)
  return INPUTS.fetch(kind) if INPUTS.key?(kind)
  return [] unless kind == 'union'

  (type['members'] || []).flat_map { |member| inputs_for(member) }
end)

define_method(:input_grid, lambda do |params|
  return [[]] if params.empty?

  grids = params.map { |param| inputs_for(param['type']) }
  grids.any?(&:empty?) ? [] : grids[0].product(*grids[1..]).first(3)
end)

define_method(:argument_inputs, lambda do |grid|
  grid.map(&:to_a)
end)

define_method(:symbol_for, lambda do |method|
  owner = method['owner'].to_s
  return method['name'] if owner.empty?

  method['class_method'] ? "#{owner}.#{method['name']}" : "#{owner}##{method['name']}"
end)

define_method(:observe, lambda do |path, method, args, root, mutate|
  command = driver_command(path, method, args, root, mutate)
  stdout, error, status = Open3.capture3(*command)
  return driver_failure(error) unless status.success?

  JSON.parse(stdout)
rescue JSON::ParserError
  driver_failure('unparseable output')
end)

define_method(:driver_command, lambda do |path, method, args, root, mutate|
  driver = File.join(Dir.tmpdir, 'tartan-cruby-caller.rb')
  File.write(driver, DRIVER)
  ['ruby', '--disable-gems', driver, path.delete_suffix('.rb'), method['owner'].to_s,
   method['name'].to_s, method['class_method'].to_s, args.to_json, mutate ? '1' : '0', root]
end)

define_method(:driver_failure, lambda do |message|
  { 'ok' => false, 'error' => 'driver', 'message' => message.strip[0, 80] }
end)

define_method(:expected?, lambda do |classes, observation|
  observation['ok'] && classes.include?(observation['class'])
end)

define_method(:relative_path, lambda do |path, root|
  File.expand_path(path).delete_prefix("#{File.expand_path(root)}/")
end)

define_method(:verdict_token, lambda do |entry|
  return entry['cutoff_reason'] if entry['cutoff_reason']

  entry['verdict']
end)

define_method(:corpus_verdicts, lambda do |report, root|
  report['methods'].each_with_object({}) do |entry, verdicts|
    verdicts["#{relative_path(entry['file'], root)}\t#{entry['symbol']}"] = verdict_token(entry)
  end
end)

define_method(:candidates, lambda do |report, _root|
  proven = report['methods'].select { |entry| entry['verdict'] == 'proven' }
  proven.group_by { |entry| entry['file'] }.flat_map { |file, entries| methods_for(file, entries) }
end)

define_method(:methods_for, lambda do |file, entries|
  index = ir_methods(file).to_h { |method| [symbol_for(method), method] }
  entries.map { |entry| (method = index[entry['symbol']]) ? [file, method] : nil }.compact
end)

define_method(:check_method, lambda do |method, file, root, mutate|
  classes = expected_classes(method['return_type'])
  return unsupported('return type is not primitive', 'return_type') unless classes

  params = method['params'] || []
  reason = parameter_problem(params)
  return unsupported(reason, 'parameter') if reason

  observations = observations_for(method, params, file, root, mutate)
  return unsupported('no inputs for the parameter types', 'inputs') unless observations

  verdict_from(observations, classes)
end)

define_method(:parameter_problem, lambda do |params|
  return 'a parameter is not primitive' unless params.all? { |param| expected_classes(param['type']) }

  nil
end)

define_method(:observations_for, lambda do |method, params, file, root, mutate|
  grid = input_grid(params)
  return nil if grid.empty?

  grid.map { |values| observe(file, method, argument_inputs(values), root, mutate) }
end)

define_method(:verdict_from, lambda do |observations, classes|
  if loaded_observations(observations).empty?
    return unsupported("the corpus file does not load: #{observations.first['message']}", 'load')
  end

  wrong = observations.find { |observation| observation['ok'] && !expected?(classes, observation) }
  return disagreement(wrong, classes) if wrong

  returned = observations.count { |observation| observation['ok'] }
  return unsupported('every call raised', 'raised') if returned.zero?

  [:agreement, "#{classes.join(' or ')} over #{returned} returning inputs", nil]
end)

define_method(:loaded_observations, lambda do |observations|
  observations.reject { |observation| observation['ok'] == false && observation['error'] == 'driver' }
end)

define_method(:unsupported, lambda do |detail, reason|
  [:unsupported, detail, reason]
end)

define_method(:disagreement, lambda do |wrong, classes|
  detail = "claimed #{classes.join(' or ')}, returned #{wrong['class']} (#{wrong['inspect']})"
  [:disagreement, detail, nil]
end)

define_method(:run, lambda do |files, root, mutate|
  report = coverage(root, files)
  results = empty_results(report, root)
  candidates(report, root).each { |file, method| record_result(results, method, file, root, mutate) }
  results
end)

define_method(:empty_results, lambda do |report, root|
  {
    agreement: [], disagreement: [], unsupported: [],
    unsupported_reasons: Hash.new(0), verdicts: corpus_verdicts(report, root)
  }
end)

define_method(:record_result, lambda do |results, method, file, root, mutate|
  category, detail, reason = check_method(method, file, root, mutate)
  results[category] << "#{symbol_for(method)} (#{detail})"
  results[:unsupported_reasons][reason] += 1 if reason
end)

define_method(:read_rows, lambda do |path|
  return [] unless File.exist?(path)

  File.readlines(path, chomp: true).each_with_object([]) do |line, rows|
    next if line.empty? || line.start_with?('#')

    cells = line.split("\t")
    rows << cells if cells.size >= 3
  end
end)

define_method(:read_hole_count, lambda do |path, rows|
  return rows.size unless File.exist?(path)

  line = File.readlines(path, chomp: true).find { |text| text.start_with?("holes\t") }
  value = line&.split("\t")&.last
  Integer(value.to_s, exception: false) || rows.size
end)

define_method(:held_problems, lambda do |rows, verdicts|
  rows.each_with_object([]) do |(file, symbol, expected), problems|
    actual = verdicts["#{file}\t#{symbol}"]
    if actual.nil?
      problems << "held method #{symbol} in #{file} is not in the corpus result"
    elsif actual != expected
      problems << "held method #{symbol} in #{file} is #{actual}, the file says #{expected}"
    end
  end
end)

define_method(:hole_problems, lambda do |rows, count, verdicts|
  problems = []
  problems << "known_holes says #{count} holes but lists #{rows.size}" if count != rows.size
  rows.each do |file, symbol, expected|
    problem = hole_problem(file, symbol, expected, verdicts["#{file}\t#{symbol}"])
    problems << problem if problem
  end
  problems
end)

define_method(:hole_problem, lambda do |file, symbol, expected, actual|
  return "known hole #{symbol} in #{file} is not in the corpus result" if actual.nil?
  return "known hole #{symbol} in #{file} is proven; remove the row" if actual == 'proven'
  return nil if actual == expected

  "known hole #{symbol} in #{file} is #{actual}, the file says #{expected}"
end)

define_method(:registry_problems, lambda do |verdicts|
  problems = []
  problems << "no held verdict registry at #{HELD_VERDICTS}" unless File.exist?(HELD_VERDICTS)
  problems << "no known holes registry at #{KNOWN_HOLES}" unless File.exist?(KNOWN_HOLES)
  held = read_rows(HELD_VERDICTS)
  holes = read_rows(KNOWN_HOLES)
  problems.concat(held_problems(held, verdicts))
  problems.concat(hole_problems(holes, read_hole_count(KNOWN_HOLES, holes), verdicts))
  problems
end)

define_method(:write_held, lambda do |verdicts|
  lines = [
    '# Verdicts held by scripts/check_cruby_corpus.rb for the pinned corpus.',
    '# A row is relative file, symbol, verdict. Proven rows may not be lost.',
    "# corpus_tag\t#{TAG}"
  ]
  verdicts.select { |_key, verdict| verdict == 'proven' }.sort.each do |key, verdict|
    lines << "#{key}\t#{verdict}"
  end
  File.write(HELD_VERDICTS, "#{lines.join("\n")}\n")
  HELD_VERDICTS
end)

define_method(:read_baseline, lambda do
  return {} unless File.exist?(BASELINE)

  File.readlines(BASELINE, chomp: true).each_with_object({}) do |line, rows|
    next if line.empty? || line.start_with?('#')

    name, value = line.split("\t")
    rows[name] = value.to_i if name && value
  end
end)

BASELINE_HEADER = [
  '# CRuby corpus agreement baseline for scripts/check_cruby_corpus.rb.'
].freeze

define_method(:baseline_lines, lambda do |results|
  lines = BASELINE_HEADER.dup
  lines << "# corpus_tag\t#{TAG}"
  lines << "agreement\t#{results[:agreement].size}"
  lines << "disagreement_max\t0"
  lines << "unsupported\t#{results[:unsupported].size}"
  UNSUPPORTED_REASONS.each do |reason|
    lines << "unsupported_#{reason}\t#{results[:unsupported_reasons][reason]}"
  end
  lines
end)

define_method(:write_baseline, lambda do |results|
  File.write(BASELINE, "#{baseline_lines(results).join("\n")}\n")
  BASELINE
end)

define_method(:compare, lambda do |results|
  baseline = read_baseline
  return ["cruby_corpus: no baseline at #{BASELINE}; run --write-baseline"] if baseline.empty?

  baseline_problems(baseline, results) + registry_problems(results[:verdicts])
end)

define_method(:baseline_problems, lambda do |baseline, results|
  agreement_problems(baseline, results) +
    unsupported_problems(baseline, results) +
    disagreement_problems(baseline, results)
end)

define_method(:agreement_problems, lambda do |baseline, results|
  return [] unless baseline.key?('agreement') && results[:agreement].size < baseline['agreement']

  ["agreement fell from #{baseline['agreement']} to #{results[:agreement].size}"]
end)

define_method(:unsupported_problems, lambda do |baseline, results|
  problems = []
  if baseline.key?('unsupported') && results[:unsupported].size != baseline['unsupported']
    problems << "unsupported changed from #{baseline['unsupported']} to #{results[:unsupported].size}"
  end
  UNSUPPORTED_REASONS.each do |reason|
    problem = reason_problem(baseline, results, reason)
    problems << problem if problem
  end
  problems
end)

define_method(:reason_problem, lambda do |baseline, results, reason|
  key = "unsupported_#{reason}"
  return nil unless baseline.key?(key)

  actual = results[:unsupported_reasons][reason]
  return nil if actual == baseline[key]

  "unsupported_#{reason} changed from #{baseline[key]} to #{actual}"
end)

define_method(:disagreement_problems, lambda do |baseline, results|
  allowed = baseline.fetch('disagreement_max', 0)
  return [] unless results[:disagreement].size > allowed

  ["#{results[:disagreement].size} disagreements, at most #{allowed} allowed"]
end)

define_method(:self_test_registries, lambda do
  lost = held_problems([['lib/a.rb', 'A#ok', 'proven']], {})
  raise 'held-verdict control did not catch a lost method' if lost.empty?

  closed = held_problems([['lib/a.rb', 'A#ok', 'cutoff.missing_contract']], { "lib/a.rb\tA#ok" => 'proven' })
  raise 'held-verdict control did not catch a closed cutoff' if closed.empty?

  holes = [['lib/a.rb', 'A#ok', 'cutoff.missing_contract']]
  closed_hole = hole_problems(holes, 1, { "lib/a.rb\tA#ok" => 'proven' })
  raise 'known-holes control did not catch a closed hole' if closed_hole.empty?

  wrong_count = hole_problems(holes, 0, { "lib/a.rb\tA#ok" => 'cutoff.missing_contract' })
  raise 'known-holes control did not catch a count mismatch' if wrong_count.empty?
end)
