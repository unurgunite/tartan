require "json"
require "socket"

require "./ir"
require "./contracts"
require "./verify"

module Tartan
  # The daemon behind `tartan server`: the same verification the CLI runs, over
  # JSON-RPC 2.0 on a unix socket, so another process can ask about many files
  # without spawning the binary per file.  The protocol is described in
  # SERVER.md; the transport is new, the verification is not.
  module Server
    extend self

    PROTOCOL_VERSION = 1

    # A request line is one JSON document, so a client that sends a megabyte of
    # source is normal and one that streams without a newline is not.  The cap
    # keeps a single connection from growing the daemon without bound.
    DEFAULT_MAX_REQUEST_BYTES = 8 * 1024 * 1024

    # A cap below this cannot carry any real source, so a mistyped value falls
    # back to the default instead of rejecting every request.
    MIN_REQUEST_BYTES = 1024

    # Each verification starts a Lean process, so a daemon that runs unlimited
    # work at once competes with itself for memory and CPU.  A request that
    # finds no slot is refused rather than queued, so the client learns it is
    # over capacity instead of waiting for a check it cannot see.
    DEFAULT_MAX_INFLIGHT = 8

    # The limits live in the environment so a deployment can raise them without
    # a rebuild, and an unparsable value keeps the safe default rather than
    # turning the daemon off.
    def max_request_bytes : Int32
      value = ENV["TARTAN_MAX_REQUEST_BYTES"]?
      return DEFAULT_MAX_REQUEST_BYTES unless value
      bytes = value.to_i?
      return DEFAULT_MAX_REQUEST_BYTES unless bytes && bytes >= MIN_REQUEST_BYTES
      bytes
    end

    def max_inflight : Int32
      value = ENV["TARTAN_MAX_INFLIGHT"]?
      return DEFAULT_MAX_INFLIGHT unless value
      count = value.to_i?
      return DEFAULT_MAX_INFLIGHT unless count && count > 0
      count
    end

    class Error < Exception
    end

    class RpcError < Exception
      getter code : Int32

      def initialize(@code : Int32, message : String)
        super(message)
      end
    end

    # A runtime report is read once per file stamp: the daemon answers many
    # requests against the same report, and reparsing a large one each time is
    # wasted work.  The stamp is (mtime, size), so a rewritten report is picked
    # up on the next request without a restart.
    class ObservedCache
      record Stamp, modification_time : Time, size : Int64

      def initialize
        @entries = Hash(String, Tuple(Stamp, Set(String))).new
      end

      def fetch(path : String) : Set(String)
        info = File.info(path)
        stamp = Stamp.new(info.modification_time, info.size)
        cached = @entries[path]?
        return cached[1] if cached && cached[0] == stamp
        symbols = Runtime.observed_symbols(path)
        @entries[path] = {stamp, symbols}
        symbols
      end
    end

    @@observed_cache = ObservedCache.new

    # The socket sits next to the cache unless the caller names one, so the
    # same `$XDG_CACHE_HOME` moves both.
    def default_socket : String
      override = ENV["TARTAN_SOCKET"]?
      return override if override && !override.empty?
      base = ENV["XDG_CACHE_HOME"]? || File.join(Path.home.to_s, ".cache")
      File.join(base, "tartan", "tartan.sock")
    end

    # Handles one line of input: a JSON-RPC request object or a batch array.
    # Returns the response line, or nil when the line held only notifications.
    def dispatch(line : String, workspace : String = Diagnostics::Verifier.project_dir) : String?
      parsed = begin
        JSON.parse(line)
      rescue JSON::ParseException
        return error_response(nil, -32700, "parse error")
      end
      if batch = parsed.as_a?
        responses = batch.compact_map { |request| response_for(request, workspace) }
        return if responses.empty?
        return JSON.build { |json| json.array { responses.each(&.to_json(json)) } }
      end
      response_for(parsed, workspace).try(&.to_json)
    end

    private def response_for(request : JSON::Any, workspace : String) : JSON::Any?
      object = request.as_h?
      return error_object(nil, -32600, "invalid request") unless object
      id = object["id"]?
      # A request without an id is a notification: it is answered by silence.
      return unless id
      begin
        method = object["method"]?.try(&.as_s?)
        return error_object(id, -32600, "invalid request") unless method
        result = case method
                 when "ping"          then ping_result
                 when "verify"        then verify_result(object["params"]?, workspace)
                 when "verify_method" then verify_method_result(object["params"]?, workspace)
                 when "infer_method"  then infer_method_result(object["params"]?, workspace)
                 else                      return error_object(id, -32601, "unknown method: #{method}")
                 end
        JSON::Any.new({"jsonrpc" => JSON::Any.new("2.0"), "id" => id, "result" => result})
      rescue ex : RpcError
        error_object(id, ex.code, ex.message || "invalid params")
      rescue ex
        error_object(id, -32603, ex.message || ex.class.name)
      end
    end

    private def ping_result : JSON::Any
      JSON::Any.new({"version" => JSON::Any.new(Tartan::VERSION), "protocol" => JSON::Any.new(PROTOCOL_VERSION.to_i64)})
    end

    # `params` is a path to a file, or the source text plus the language whose
    # extension names the frontend.  Either way the answer carries the same
    # report objects `tartan verify --format json` prints.  `timeout_ms` bounds
    # how long the daemon waits before answering; the check itself keeps running
    # in the background and warms the cache.
    private def verify_result(params : JSON::Any?, workspace : String) : JSON::Any
      object = params.try(&.as_h?) || raise RpcError.new(-32602, "params must be an object")
      timeout_ms = parse_timeout_ms(object)
      name = request_name(object)
      check = -> do
        verify_outcome_for(object, name, workspace)
      end
      outcome = begin
        timeout_ms ? run_with_deadline(timeout_ms) { check.call } : check.call
      rescue ex : RpcError
        raise ex
      rescue ex
        return failure_json(name, ex)
      end
      outcome_json(outcome)
    end

    # One method's report, with the same report and `types` fields a file run
    # carries, so a client can ask about the method it edited without checking
    # the rest of the file.
    private def verify_method_result(params : JSON::Any?, workspace : String) : JSON::Any
      object = params.try(&.as_h?) || raise RpcError.new(-32602, "params must be an object")
      symbol = method_symbol(object)
      timeout_ms = parse_timeout_ms(object)
      name = request_name(object)
      check = -> do
        result, actual_name = translated(object, name)
        method = find_method(result, symbol, actual_name)
        method_outcome_json(result, method, actual_name, workspace, observed_symbols(object))
      end
      begin
        timeout_ms ? run_with_deadline(timeout_ms) { check.call } : check.call
      rescue ex : RpcError
        raise ex
      rescue ex
        failure_json(name, ex)
      end
    end

    # The method's declared and inferred types only.  No Lean run: this is the
    # answer a formatter or an editor needs, and it only needs the frontend.
    private def infer_method_result(params : JSON::Any?, workspace : String) : JSON::Any
      object = params.try(&.as_h?) || raise RpcError.new(-32602, "params must be an object")
      symbol = method_symbol(object)
      result, name = translated(object, request_name(object))
      method = find_method(result, symbol, name)
      JSON::Any.new({
        "file"   => JSON::Any.new(name),
        "symbol" => JSON::Any.new(method.symbol),
        "types"  => JSON.parse(IR::Serializer.dump_types(method)),
      })
    end

    # A runtime report marks methods that tests exercised, the same way
    # `tartan verify --runtime-report` does.  A path that cannot be read or
    # parsed is an invalid parameter, not an internal failure.
    private def observed_symbols(object : Hash(String, JSON::Any)) : Set(String)?
      path = object["runtime_report"]?.try(&.as_s?)
      return unless path
      raise RpcError.new(-32602, "runtime_report must be a path") if path.empty?
      @@observed_cache.fetch(path)
    rescue ex : IO::Error
      raise RpcError.new(-32602, "runtime_report could not be read: #{ex.message}")
    rescue ex : JSON::ParseException
      raise RpcError.new(-32602, "runtime_report is not a valid runtime report: #{ex.message}")
    end

    private def parse_timeout_ms(object : Hash(String, JSON::Any)) : Int64?
      raw = object["timeout_ms"]?
      return unless raw
      value = raw.as_i64?
      raise RpcError.new(-32602, "timeout_ms must be a positive integer") if value.nil? || value <= 0
      value
    end

    private def method_symbol(object : Hash(String, JSON::Any)) : String
      symbol = object["symbol"]?.try(&.as_s?)
      raise RpcError.new(-32602, "symbol is required") if symbol.nil? || symbol.empty?
      symbol
    end

    private def request_name(object : Hash(String, JSON::Any)) : String
      path = object["path"]?.try(&.as_s?)
      language = object["language"]?.try(&.as_s?)
      path || object["file"]?.try(&.as_s?) || (language ? source_name("source", language) : "source")
    end

    private def translated(object : Hash(String, JSON::Any), name : String) : Tuple(Frontends::Syntax::Result, String)
      path = object["path"]?.try(&.as_s?)
      source = object["source"]?.try(&.as_s?)
      language = object["language"]?.try(&.as_s?)
      declarations = object["declarations"]?.try(&.as_s?).try { |decl_path| Contracts::Declarations.load(decl_path) }
      if path
        {Frontends.translate_file(path, declarations), name}
      elsif source && language
        actual = source_name(name, language)
        {Frontends.translate(source, actual, declarations), actual}
      else
        raise RpcError.new(-32602, source ? "language is required with source" : "path or source is required")
      end
    end

    private def find_method(result : Frontends::Syntax::Result, symbol : String, name : String) : IR::Method
      method = result.methods.find { |candidate| candidate.symbol == symbol }
      return method if method
      raise RpcError.new(-32602, "no method #{symbol} in #{name}")
    end

    private def method_outcome_json(
      result : Frontends::Syntax::Result,
      method : IR::Method,
      name : String,
      workspace : String,
      observed : Set(String)? = nil,
    ) : JSON::Any
      report = begin
        outcome = Verify.method_report(method, Process.find_executable("lake"), workspace)
        observed ? outcome.with_observed(observed.includes?(method.symbol)) : outcome
      rescue ex
        Verify.failure_report(ex)
      end
      cutoffs = result.cutoffs.select { |cutoff| cutoff.symbol == method.symbol }
      fields = {
        "symbol" => JSON::Any.new(method.symbol),
        "report" => report_any(report),
      }
      fields["types"] = JSON.parse(IR::Serializer.dump_types(method))
      JSON::Any.new({
        "file"      => JSON::Any.new(name),
        "exit_code" => JSON::Any.new(report.exit_code.to_i64),
        "reports"   => JSON::Any.new([JSON::Any.new(fields)]),
        "cutoffs"   => JSON::Any.new(cutoffs.map { |cutoff| cutoff_any(cutoff) }),
      })
    end

    private def verify_outcome_for(object : Hash(String, JSON::Any), name : String, workspace : String) : Verify::Outcome
      path = object["path"]?.try(&.as_s?)
      source = object["source"]?.try(&.as_s?)
      language = object["language"]?.try(&.as_s?)
      declarations = object["declarations"]?.try(&.as_s?).try { |decl_path| Contracts::Declarations.load(decl_path) }
      verify_outcome(path, source, language, name, declarations, workspace, observed_symbols(object))
    end

    # Fibers are cooperative, so the work has to be spawned for the deadline to
    # be noticed; it cannot be cancelled, and keeps running after the timeout.
    def run_with_deadline(timeout_ms : Int64, &block : -> T) : T forall T
      results = Channel(T | Exception).new(1)
      spawn do
        results.send(block.call)
      rescue ex
        results.send(ex)
      end
      select
      when value = results.receive
        raise value if value.is_a?(Exception)
        value
      when timeout(timeout_ms.milliseconds)
        raise RpcError.new(-32000, "request timed out after #{timeout_ms} ms")
      end
    end

    private def verify_outcome(
      path : String?,
      source : String?,
      language : String?,
      name : String,
      declarations : Contracts::Declarations::Set?,
      workspace : String,
      observed : Set(String)? = nil,
    ) : Verify::Outcome
      if path
        Verify.file(path, declarations, workspace: workspace, observed: observed)
      elsif source && language
        Verify.source(source, source_name(name, language), declarations, workspace: workspace, observed: observed)
      else
        raise RpcError.new(-32602, source ? "language is required with source" : "path or source is required")
      end
    end

    # A file that could not be checked at all is still a report, so the client
    # reads the same code the CLI prints for it.
    private def failure_json(name : String, ex : Exception) : JSON::Any
      report = Verify.failure_report(ex)
      JSON::Any.new({
        "file"      => JSON::Any.new(name),
        "exit_code" => JSON::Any.new(report.exit_code.to_i64),
        "reports"   => JSON::Any.new([JSON::Any.new({"symbol" => JSON::Any.new(name), "report" => report_any(report)})]),
        "cutoffs"   => JSON::Any.new([] of JSON::Any),
      })
    end

    # A source buffer has no path of its own, so the language gives it an
    # extension and the frontend picks it the way it picks a file's.
    private def source_name(name : String, language : String) : String
      return name if name.ends_with?(".rb") || name.ends_with?(".cr")
      case language
      when "ruby"    then "#{name}.rb"
      when "crystal" then "#{name}.cr"
      else                raise RpcError.new(-32602, "unknown language: #{language}")
      end
    end

    private def outcome_json(outcome : Verify::Outcome) : JSON::Any
      JSON::Any.new({
        "file"      => JSON::Any.new(outcome.file),
        "exit_code" => JSON::Any.new(outcome.exit_code.to_i64),
        "reports"   => JSON::Any.new(outcome.entries.map { |entry| report_entry_any(entry) }),
        "cutoffs"   => JSON::Any.new(outcome.cutoffs.map { |cutoff| cutoff_any(cutoff) }),
      })
    end

    # A report entry carries the method's types beside the verdict when the
    # entry came from a method, so a client can name the inferred type without
    # a second `tartan ir` call.  Synthetic file-level entries have no types.
    private def report_entry_any(entry : Verify::Entry) : JSON::Any
      fields = {
        "symbol" => JSON::Any.new(entry.symbol),
        "report" => report_any(entry.report),
      }
      if method = entry.method
        fields["types"] = JSON.parse(IR::Serializer.dump_types(method))
      end
      JSON::Any.new(fields)
    end

    private def cutoff_any(cutoff : IR::CutoffEvent) : JSON::Any
      JSON.parse(String.build { |io| JSON.build(io) { |json| cutoff.to_json(json) } })
    end

    private def report_any(report : Diagnostics::Report) : JSON::Any
      JSON.parse(report.to_json)
    end

    def error_response(id : JSON::Any?, code : Int32, message : String) : String
      error_object(id, code, message).to_json
    end

    private def error_object(id : JSON::Any?, code : Int32, message : String) : JSON::Any
      JSON::Any.new({
        "jsonrpc" => JSON::Any.new("2.0"),
        "id"      => id || JSON::Any.new(nil),
        "error"   => JSON::Any.new({"code" => JSON::Any.new(code.to_i64), "message" => JSON::Any.new(message)}),
      })
    end

    # The requests a daemon will run at once.  It is a channel so a fiber that
    # finds no slot does not spin, and `try_acquire` never blocks, so a full
    # daemon answers on the connection it already holds.
    class Slots
      def initialize(capacity : Int32)
        @slots = Channel(Nil).new(capacity)
        capacity.times { @slots.send(nil) }
      end

      def try_acquire : Bool
        select
        when @slots.receive
          true
        else
          false
        end
      end

      def release : Nil
        @slots.send(nil)
      end
    end

    # A bound unix socket answering requests until it is closed.
    class Daemon
      getter path : String
      getter workspace : String
      @stopped = false
      @closed = false

      def initialize(@path : String, @workspace : String = Diagnostics::Verifier.project_dir)
        @slots = Slots.new(Server.max_inflight)
      end

      def bind : Nil
        Dir.mkdir_p(File.dirname(@path))
        remove_stale
        @server = UNIXServer.new(@path)
        File.chmod(@path, 0o600)
      end

      # A blocking accept never yields, so a signal handler would wait for a
      # connection that is not coming.  The read timeout hands control back to
      # the event loop, where `stop` from a signal handler is noticed.  Closing
      # the listener from inside the handler deadlocks, so the handler only
      # sets the flag and `close` runs in the loop's own fiber.
      def serve : Nil
        server = @server || raise Error.new("server is not bound")
        server.read_timeout = 0.25.seconds
        until @stopped
          client = begin
            server.accept?
          rescue IO::TimeoutError
            Fiber.yield
            next
          rescue IO::Error
            break
          end
          spawn handle_client(client) if client
        end
      end

      # Safe to call from a signal handler: it only sets the flag.
      def stop : Nil
        @stopped = true
        nil
      end

      def close : Nil
        return if @closed
        @closed = true
        @server.try(&.close)
        File.delete(@path) if File.exists?(@path)
      rescue File::Error
      end

      private def remove_stale : Nil
        return unless File.exists?(@path)
        begin
          UNIXSocket.open(@path) { }
          raise Error.new("another tartan server is listening on #{@path}")
        rescue Socket::ConnectError
          File.delete(@path)
        end
      end

      private def handle_client(client : UNIXSocket) : Nil
        max_bytes = Server.max_request_bytes
        while line = client.gets(chomp: false, limit: max_bytes)
          if !line.ends_with?('\n') && line.bytesize == max_bytes
            drain_line(client)
            client.puts Server.error_response(nil, -32600, "request exceeds #{max_bytes} bytes")
            next
          end
          next if line.strip.empty?
          answer(client, line)
        end
      rescue IO::Error
      ensure
        client.close rescue nil
      end

      private def answer(client : UNIXSocket, line : String) : Nil
        unless @slots.try_acquire
          client.puts Server.error_response(nil, -32005, "server busy: #{Server.max_inflight} requests in flight")
          return
        end
        begin
          response = Server.dispatch(line, @workspace)
          client.puts response if response
        ensure
          @slots.release
        end
      end

      # An oversized line is discarded to its newline so the next request on the
      # same connection is read from the right place.
      private def drain_line(client : UNIXSocket) : Nil
        while chunk = client.gets(chomp: false, limit: 65_536)
          break if chunk.ends_with?('\n')
        end
      end
    end
  end
end
