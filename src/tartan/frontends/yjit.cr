require "../ir"

module Tartan
  module Frontends
    # Replay a YJIT compile log against the small block-version model in
    # `Tartan.YJIT`.
    #
    # Ruby's `--yjit-log` prints one line per compiled block:
    #
    #     1798471801.809599: grow@corpus/jit/bignum_ivar_in_loop.rb:8 (index: 0)
    #
    # The log carries no type information, so the replay checks the version
    # lifecycle rather than guard refinement. YJIT keeps one block version per
    # encoded type context (`find_block_version`) up to a per-block limit
    # (`limit_block_versions`, four non-inline versions), so compiles of the
    # same block id without a modelled invalidation install context versions
    # until the limit is reached; a compile past the limit is a candidate.
    # Chain-dependent compiles (`chain_depth`) bypass the limit in YJIT, and a
    # side-exit sample with no modelled guard is a candidate.
    module YJIT
      extend self

      class ParseError < Exception
      end

      # One compile or invalidation event read from the log.
      struct Event
        getter kind : String
        getter timestamp : Float64
        getter name : String
        getter file : String
        getter line : Int32
        getter index : Int32
        getter chain_depth : Int32?
        getter version : Int32

        def initialize(
          @kind : String,
          @timestamp : Float64,
          @name : String,
          @file : String,
          @line : Int32,
          @index : Int32,
          @chain_depth : Int32?,
          @version : Int32,
        )
        end

        def key : String
          "#{@name}@#{@file}:#{@line}##{@index}"
        end

        def location : String
          "#{@name}@#{@file}:#{@line}"
        end
      end

      # One side-exit sample line, kept apart from compile events.
      struct SideExit
        getter name : String
        getter file : String
        getter line : Int32
        getter index : Int32?
        getter count : Int32

        def initialize(
          @name : String,
          @file : String,
          @line : Int32,
          @index : Int32?,
          @count : Int32,
        )
        end

        def key : String
          if idx = @index
            "#{@name}@#{@file}:#{@line}##{idx}"
          else
            "#{@name}@#{@file}:#{@line}"
          end
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "name", name
            json.field "file", file
            json.field "line", line
            json.field "index", index
            json.field "count", count
          end
        end
      end

      # A possible mismatch between the log and the block-version model.
      # It is a triage candidate, not a verdict.
      struct Candidate
        getter kind : String
        getter name : String
        getter file : String
        getter line : Int32
        getter index : Int32?
        getter message : String
        getter repro : String

        def initialize(
          @kind : String,
          @name : String,
          @file : String,
          @line : Int32,
          @index : Int32?,
          @message : String,
          @repro : String,
        )
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "kind", kind
            json.field "name", name
            json.field "file", file
            json.field "line", line
            json.field "index", index
            json.field "message", message
            json.field "repro", repro
          end
        end
      end

      struct Iseq
        getter name : String
        getter file : String
        getter line : Int32

        def initialize(@name : String, @file : String, @line : Int32)
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "name", name
            json.field "file", file
            json.field "line", line
          end
        end
      end

      # The per-block version limit YJIT applies before reusing one generic
      # context (`--yjit-max-versions`, default 4).
      MAX_BLOCK_VERSIONS = 4

      class BlockInfo
        getter name : String
        getter file : String
        getter line : Int32
        getter index : Int32
        property compiles : Int32 = 0
        property invalidations : Int32 = 0
        property version : Int32 = 0
        property versions : Int32 = 0
        property? chained : Bool = false

        def initialize(@name : String, @file : String, @line : Int32, @index : Int32)
        end

        def install(chain_depth : Int32?) : Nil
          @compiles += 1
          @versions += 1
          @chained = true if (depth = chain_depth) && depth > 0
        end

        def invalidate : Nil
          @invalidations += 1
          @version += 1
          @versions = 0
          @chained = false
          nil
        end

        def to_json(json : JSON::Builder) : Nil
          json.object do
            json.field "name", name
            json.field "file", file
            json.field "line", line
            json.field "index", index
            json.field "compiles", compiles
            json.field "invalidations", invalidations
            json.field "version", version
            json.field "versions", versions
            json.field "chained", chained?
          end
        end
      end

      class Report
        getter log : String
        getter functions : Array(Iseq)
        getter blocks : Array(BlockInfo)
        getter side_exits : Array(SideExit)
        getter candidates : Array(Candidate)
        getter compile_events : Int32
        getter invalidations : Int32
        getter side_exit_count : Int32
        getter unparsed : Int32

        def initialize(
          @log : String,
          @functions : Array(Iseq),
          @blocks : Array(BlockInfo),
          @side_exits : Array(SideExit),
          @candidates : Array(Candidate),
          @compile_events : Int32,
          @invalidations : Int32,
          @side_exit_count : Int32,
          @unparsed : Int32,
        )
        end

        def candidates? : Bool
          !@candidates.empty?
        end
      end

      # Parsed events and samples from one log text.
      class Log
        getter events : Array(Event)
        getter side_exits : Array(SideExit)
        getter unparsed : Int32

        def initialize(@events : Array(Event), @side_exits : Array(SideExit), @unparsed : Int32)
        end
      end

      module Parser
        extend self

        COMPILE    = /\A(\d+(?:\.\d+)?): (.+) \(index: (\d+)(?:, chain_depth: (\d+))?\)\z/
        INVALIDATE = /\A(?:(\d+(?:\.\d+)?): )?invalidate (.+)\z/
        SIDE_EXIT  = /\A(?:(\d+(?:\.\d+)?): )?side_exit (.+)\z/
        LOCATION   = /\A(.+)@(.+):(\d+)\z/
        INDEXED    = /\A(.+) \(index: (\d+)\)\z/

        def parse(source : String) : Log
          events = [] of Event
          side_exits = [] of SideExit
          compile_counts = {} of String => Int32
          unparsed = 0
          source.each_line do |raw|
            line = raw.strip
            next if line.empty?
            unless parse_line(line, events, side_exits, compile_counts)
              unparsed += 1
            end
          end
          Log.new(events, side_exits, unparsed)
        end

        private def parse_line(
          line : String,
          events : Array(Event),
          side_exits : Array(SideExit),
          compile_counts : Hash(String, Int32),
        ) : Bool
          if match = INVALIDATE.match(line)
            return parse_invalidate(match, events, compile_counts)
          end
          if match = SIDE_EXIT.match(line)
            return parse_side_exit(match, side_exits)
          end
          if match = COMPILE.match(line)
            return parse_compile(match, events, compile_counts)
          end
          false
        end

        private def parse_compile(
          match : Regex::MatchData,
          events : Array(Event),
          compile_counts : Hash(String, Int32),
        ) : Bool
          location = location_parts(match[2])
          return false unless location
          name, file, line = location
          index = match[3].to_i
          key = event_key(name, file, line, index)
          version = compile_counts[key]? || 0
          compile_counts[key] = version + 1
          events << Event.new("compile", match[1].to_f64, name, file, line, index, depth(match), version)
          true
        end

        private def depth(match : Regex::MatchData) : Int32?
          value = match[4]?
          return if value.nil? || value.empty?
          value.to_i
        end

        private def parse_invalidate(
          match : Regex::MatchData,
          events : Array(Event),
          compile_counts : Hash(String, Int32),
        ) : Bool
          body, index = split_index(match[2])
          location = location_parts(body)
          return false unless location
          name, file, line = location
          key = event_key(name, file, line, index)
          events << Event.new(
            "invalidate",
            match[1]?.try(&.to_f64) || 0.0,
            name,
            file,
            line,
            index,
            nil,
            compile_counts[key]? || 0,
          )
          true
        end

        private def parse_side_exit(
          match : Regex::MatchData,
          side_exits : Array(SideExit),
        ) : Bool
          body = match[2]
          unless count_match = /\A(.+) count: (\d+)\z/.match(body)
            return false
          end
          body, index = split_index(count_match[1])
          location = location_parts(body)
          return false unless location
          name, file, line = location
          side_exits << SideExit.new(name, file, line, index, count_match[2].to_i)
          true
        end

        private def split_index(text : String) : Tuple(String, Int32)
          if indexed = INDEXED.match(text)
            {indexed[1], indexed[2].to_i}
          else
            {text, 0}
          end
        end

        private def event_key(name : String, file : String, line : Int32, index : Int32) : String
          "#{name}@#{file}:#{line}##{index}"
        end

        private def location_parts(text : String) : Tuple(String, String, Int32)?
          match = LOCATION.match(text)
          return unless match
          {match[1], match[2], match[3].to_i}
        end
      end

      # Audit a YJIT log file on disk.
      def audit_file(path : String) : Report
        source = File.read(path)
        audit_log(source, path)
      rescue ex : File::Error
        raise ParseError.new("cannot read #{path}: #{ex.message}")
      end

      # Audit a YJIT log held in memory.
      def audit_log(source : String, path : String = "<log>") : Report
        report_from(Parser.parse(source), path)
      end

      private def report_from(log : Log, path : String) : Report
        states = {} of String => BlockInfo
        functions = {} of String => Iseq
        compile_events, invalidations = replay_events(log, states, functions)
        candidates = version_candidates(states, path) + side_exit_candidates(log, path)
        Report.new(
          path,
          sorted_functions(functions),
          sorted_blocks(states),
          log.side_exits,
          candidates,
          compile_events,
          invalidations,
          log.side_exits.sum(&.count),
          log.unparsed,
        )
      end

      private def replay_events(
        log : Log,
        states : Hash(String, BlockInfo),
        functions : Hash(String, Iseq),
      ) : Tuple(Int32, Int32)
        compile_events = 0
        invalidations = 0
        log.events.each do |event|
          block = block_for(states, event)
          functions["#{event.name}@#{event.file}:#{event.line}"] ||= Iseq.new(event.name, event.file, event.line)
          if event.kind == "invalidate"
            invalidations += 1
            block.invalidate
          else
            compile_events += 1
            block.install(event.chain_depth)
          end
        end
        {compile_events, invalidations}
      end

      private def version_candidates(states : Hash(String, BlockInfo), path : String) : Array(Candidate)
        candidates = [] of Candidate
        states.each_value do |block|
          next if block.chained?
          next unless block.versions > MAX_BLOCK_VERSIONS
          candidates << version_candidate(block, path)
        end
        candidates
      end

      private def side_exit_candidates(log : Log, path : String) : Array(Candidate)
        log.side_exits.map { |sample| side_exit_candidate(sample, path) }
      end

      private def sorted_functions(functions : Hash(String, Iseq)) : Array(Iseq)
        functions.values.sort_by! { |function| {function.name, function.file, function.line} }
      end

      private def sorted_blocks(states : Hash(String, BlockInfo)) : Array(BlockInfo)
        states.values.sort_by! { |block| {block.name, block.file, block.line, block.index} }
      end

      private def block_for(states : Hash(String, BlockInfo), event : Event) : BlockInfo
        key = event.key
        states[key] ||= BlockInfo.new(event.name, event.file, event.line, event.index)
      end

      private def version_candidate(block : BlockInfo, log_path : String) : Candidate
        Candidate.new(
          "block_version",
          block.name,
          block.file,
          block.line,
          block.index,
          "#{block.name}@#{block.file}:#{block.line} (index: #{block.index}) was compiled #{block.versions} times without a modelled invalidation, past the #{MAX_BLOCK_VERSIONS}-version block limit",
          repro_for(block.file, log_path, false),
        )
      end

      private def side_exit_candidate(sample : SideExit, log_path : String) : Candidate
        Candidate.new(
          "side_exit",
          sample.name,
          sample.file,
          sample.line,
          sample.index,
          "side exit sample on #{sample.name}@#{sample.file}:#{sample.line} (#{sample.count} times) has no modelled guard",
          repro_for(sample.file, log_path, true),
        )
      end

      private def repro_for(file : String, log_path : String, trace_exits : Bool) : String
        target = file.starts_with?("<") || file == "-e" ? "<script>" : file
        flags = "--yjit --yjit-call-threshold=2 --yjit-log=#{log_path}"
        flags += " --yjit-trace-exits" if trace_exits
        "ruby #{flags} #{target}"
      end
    end
  end
end
