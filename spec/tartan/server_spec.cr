require "../spec_helper"
require "file_utils"

private def with_server_source(source : String, name : String = "sample.cr", &)
  dir = File.tempname("tartan-server-src")
  Dir.mkdir_p(dir)
  path = File.join(dir, name)
  File.write(path, source)
  begin
    yield path
  ensure
    FileUtils.rm_rf(dir)
  end
end

private def with_daemon(workspace : String = ".", &)
  path = File.tempname("tartan-server") + ".sock"
  daemon = Tartan::Server::Daemon.new(path, workspace)
  daemon.bind
  done = Channel(Nil).new
  spawn do
    daemon.serve
    done.send nil
  end
  begin
    yield path, daemon
  ensure
    daemon.stop
    done.receive
    daemon.close
  end
end

private def server_ask(socket : UNIXSocket, payload : String) : String
  socket.puts payload
  socket.gets || raise "no response"
end

private def server_json(payload : String) : JSON::Any
  response = Tartan::Server.dispatch(payload)
  return JSON.parse(response) if response
  raise "no response for #{payload}"
end

private def server_verify_request(path : String, id : Int32 = 1) : String
  %({"jsonrpc":"2.0","id":#{id},"method":"verify","params":{"path":#{path.to_json}}})
end

private def server_ruby_client(ruby : String, client : String, socket : String, files : Array(String)) : Tuple(Int32, String, String)
  output = IO::Memory.new
  error = IO::Memory.new
  status = Process.run(ruby, [client, socket] + files, output: output, error: error)
  {status.exit_code, output.to_s, error.to_s}
end

private def write_server_cache(root : String) : Tuple(String, String)
  workspace = File.join(root, "workspace")
  counter = File.join(root, "runs")
  lake = File.join(root, "lake")
  olean = File.join(workspace, ".lake", "build", "lib", "lean", "Tartan.olean")
  Dir.mkdir_p(File.join(root, "cache"))
  Dir.mkdir_p(File.dirname(olean))
  File.write(olean, "")
  File.write(File.join(workspace, "lakefile.lean"), "")
  File.write(lake, "#!/bin/sh\necho run >> #{counter}\nexit 0\n")
  File.chmod(lake, 0o755)
  {workspace, counter}
end

private def runtime_report_json(calls : Hash(String, Int32)) : String
  JSON.build do |json|
    json.object do
      json.field "schema_version", 1
      json.field "methods" do
        json.array do
          calls.each do |symbol, count|
            json.object do
              json.field "symbol", symbol
              json.field "calls", count
            end
          end
        end
      end
    end
  end
end

private def with_runtime_report(calls : Hash(String, Int32), &)
  path = File.tempname("tartan-runtime") + ".json"
  File.write(path, runtime_report_json(calls))
  begin
    yield path
  ensure
    File.delete(path)
  end
end

# The cache stores a verdict only when the workspace's Lean libraries are built,
# so the spec builds the marker and points the cache at a temp directory.
private def with_server_cache(&)
  previous_cache = ENV["TARTAN_CACHE_DIR"]?
  previous_path = ENV["PATH"]?
  root = File.tempname("tartan-server")
  workspace, counter = write_server_cache(root)
  ENV["TARTAN_CACHE_DIR"] = File.join(root, "cache")
  ENV["PATH"] = "#{root}:#{previous_path}"
  begin
    yield workspace, counter
  ensure
    ENV.delete("TARTAN_CACHE_DIR")
    ENV["TARTAN_CACHE_DIR"] = previous_cache if previous_cache
    if previous_path
      ENV["PATH"] = previous_path
    else
      ENV.delete("PATH")
    end
    FileUtils.rm_rf(root)
  end
end

private def server_ruby_available? : Bool
  !Process.find_executable("ruby").nil?
end

private def server_lake_runs(counter : String) : Int32
  return 0 unless File.exists?(counter)
  File.read(counter).lines.size
end

describe Tartan::Server do
  it "answers ping with the release and protocol version" do
    response = server_json(%({"jsonrpc":"2.0","id":1,"method":"ping"}))

    response["result"]["version"].as_s.should eq(Tartan::VERSION)
    response["result"]["protocol"].as_i.should eq(Tartan::Server::PROTOCOL_VERSION)
  end

  it "reports the same report object as verify --format json" do
    with_server_source("def wrong : String\n  1 + 2\nend\n") do |path|
      response = server_json(server_verify_request(path))
      result = response["result"]
      report = result["reports"].as_a.first

      result["exit_code"].as_i.should eq(1)
      report["symbol"].as_s.should eq("wrong")
      report["types"]["return_type"]["kind"].as_s.should eq("string")
      report["types"]["inferred_return_type"]["kind"].as_s.should eq("int")

      output = IO::Memory.new
      code = Tartan::CLI.run(["verify", path, "--format", "json"], output, IO::Memory.new)
      code.should eq(1)
      report["report"].should eq(JSON.parse(output.to_s.lines.first))
    end
  end

  it "checks source text when the client has no file on disk" do
    request = {
      "jsonrpc" => "2.0", "id" => 7, "method" => "verify",
      "params" => {"source" => "def wrong : String\n  1 + 2\nend\n", "language" => "crystal", "file" => "buffer.cr"},
    }.to_json
    response = server_json(request)

    result = response["result"]
    result["file"].as_s.should eq("buffer.cr")
    result["reports"].as_a.first["report"]["diagnostics"].as_a.first["code"].as_s.should eq("tartan.refuted_obligation")
  end

  it "reports a missing file as the CLI does" do
    response = server_json(server_verify_request("/nonexistent/sample.cr"))

    report = response["result"]["reports"].as_a.first["report"]
    report["diagnostics"].as_a.first["code"].as_s.should eq("tartan.io_error")
    response["result"]["exit_code"].as_i.should eq(2)
  end

  it "answers a batch array in request order" do
    with_server_source("def wrong : String\n  1 + 2\nend\n") do |path|
      batch = "[#{server_verify_request(path, 1)},{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}]"
      responses = server_json(batch)

      responses.as_a.size.should eq(2)
      responses.as_a[0]["id"].as_i.should eq(1)
      responses.as_a[0]["result"]["reports"].as_a.size.should eq(1)
      responses.as_a[1]["id"].as_i.should eq(2)
    end
  end

  it "separates protocol errors from file reports" do
    parse = server_json("not json")
    parse["error"]["code"].as_i.should eq(-32700)

    unknown = server_json(%({"jsonrpc":"2.0","id":1,"method":"sweep"}))
    unknown["error"]["code"].as_i.should eq(-32601)

    missing = server_json(%({"jsonrpc":"2.0","id":1,"method":"verify","params":{}}))
    missing["error"]["code"].as_i.should eq(-32602)

    language = server_json(%({"jsonrpc":"2.0","id":1,"method":"verify","params":{"source":"1","language":"go"}}))
    language["error"]["code"].as_i.should eq(-32602)

    zero = server_json(%({"jsonrpc":"2.0","id":1,"method":"verify","params":{"source":"1","language":"ruby","timeout_ms":0}}))
    zero["error"]["code"].as_i.should eq(-32602)

    word = server_json(%({"jsonrpc":"2.0","id":1,"method":"verify","params":{"source":"1","language":"ruby","timeout_ms":"soon"}}))
    word["error"]["code"].as_i.should eq(-32602)

    Tartan::Server.dispatch(%({"jsonrpc":"2.0","method":"ping"})).should be_nil
  end

  it "answers work that runs past the deadline with a timeout error" do
    started = Time.instant
    error = expect_raises(Tartan::Server::RpcError, /timed out after 5 ms/) do
      Tartan::Server.run_with_deadline(5) do
        sleep 100.milliseconds
        "late"
      end
    end
    error.code.should eq(-32000)
    (Time.instant - started).should be < 5.seconds
  end

  it "passes timeout_ms through to verification" do
    response = server_json(%({"jsonrpc":"2.0","id":1,"method":"verify","params":{"source":"def fresh\\n  1 + 2\\nend\\n","language":"ruby","timeout_ms":60000}}))
    response["id"].as_i.should eq(1)
    response.as_h.has_key?("result").should be_true
  end

  it "rejects a request line over the byte cap and keeps the connection" do
    with_daemon do |socket_path, _|
      socket = UNIXSocket.new(socket_path)
      socket.puts "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"verify\",\"params\":{\"source\":\"" + "a" * Tartan::Server.max_request_bytes + "\"}}"
      rejected = JSON.parse(socket.gets || raise "no response")
      rejected["error"]["code"].as_i.should eq(-32600)
      rejected["error"]["message"].as_s.should contain("request exceeds")

      ping = JSON.parse(server_ask(socket, %({"jsonrpc":"2.0","id":2,"method":"ping"})))
      ping["result"]["protocol"].as_i.should eq(Tartan::Server::PROTOCOL_VERSION)
      socket.close
    end
  end

  it "honours TARTAN_MAX_REQUEST_BYTES for the line cap" do
    previous = ENV["TARTAN_MAX_REQUEST_BYTES"]?
    ENV["TARTAN_MAX_REQUEST_BYTES"] = "1024"
    begin
      Tartan::Server.max_request_bytes.should eq(1024)
      with_daemon do |socket_path, _|
        socket = UNIXSocket.new(socket_path)
        socket.puts "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"verify\",\"params\":{\"source\":\"" + "a" * 2048 + "\"}}"
        rejected = JSON.parse(socket.gets || raise "no response")
        rejected["error"]["code"].as_i.should eq(-32600)
        rejected["error"]["message"].as_s.should contain("1024")
        socket.close
      end
    ensure
      if previous
        ENV["TARTAN_MAX_REQUEST_BYTES"] = previous
      else
        ENV.delete("TARTAN_MAX_REQUEST_BYTES")
      end
    end
  end

  it "falls back to the default caps when the environment values are unusable" do
    {nil => Tartan::Server::DEFAULT_MAX_REQUEST_BYTES, "not-a-number" => Tartan::Server::DEFAULT_MAX_REQUEST_BYTES, "10" => Tartan::Server::DEFAULT_MAX_REQUEST_BYTES, "2048" => 2048}.each do |raw, expected|
      previous = ENV["TARTAN_MAX_REQUEST_BYTES"]?
      if raw
        ENV["TARTAN_MAX_REQUEST_BYTES"] = raw
      else
        ENV.delete("TARTAN_MAX_REQUEST_BYTES")
      end
      begin
        Tartan::Server.max_request_bytes.should eq(expected)
      ensure
        if previous
          ENV["TARTAN_MAX_REQUEST_BYTES"] = previous
        else
          ENV.delete("TARTAN_MAX_REQUEST_BYTES")
        end
      end
    end

    {nil => Tartan::Server::DEFAULT_MAX_INFLIGHT, "0" => Tartan::Server::DEFAULT_MAX_INFLIGHT, "-1" => Tartan::Server::DEFAULT_MAX_INFLIGHT, "2" => 2}.each do |raw, expected|
      previous = ENV["TARTAN_MAX_INFLIGHT"]?
      if raw
        ENV["TARTAN_MAX_INFLIGHT"] = raw
      else
        ENV.delete("TARTAN_MAX_INFLIGHT")
      end
      begin
        Tartan::Server.max_inflight.should eq(expected)
      ensure
        if previous
          ENV["TARTAN_MAX_INFLIGHT"] = previous
        else
          ENV.delete("TARTAN_MAX_INFLIGHT")
        end
      end
    end
  end

  it "refuses a request when every in-flight slot is taken" do
    slots = Tartan::Server::Slots.new(1)
    slots.try_acquire.should be_true
    slots.try_acquire.should be_false
    slots.release
    slots.try_acquire.should be_true
  end

  it "serves requests over a socket and removes the socket on close" do
    path = File.tempname("tartan-server") + ".sock"
    daemon = Tartan::Server::Daemon.new(path)
    daemon.bind
    done = Channel(Nil).new
    spawn do
      daemon.serve
      done.send nil
    end
    socket = UNIXSocket.new(path)
    response = JSON.parse(server_ask(socket, %({"jsonrpc":"2.0","id":1,"method":"ping"})))
    socket.close
    response["result"]["protocol"].as_i.should eq(Tartan::Server::PROTOCOL_VERSION)
    daemon.stop
    done.receive
    daemon.close
    File.exists?(path).should be_false
  end

  it "refuses to bind over a live daemon" do
    with_daemon do |path, _|
      second = Tartan::Server::Daemon.new(path)
      expect_raises(Tartan::Server::Error, /another tartan server/) { second.bind }
    end
  end

  it "lets a Ruby client check files through the socket" do
    pending! "ruby is not on PATH" unless server_ruby_available?
    ruby = Process.find_executable("ruby").to_s
    fixture = File.expand_path("../fixtures/server_client.rb", __DIR__)
    with_server_source("def wrong : String\n  1 + 2\nend\n") do |path|
      with_daemon do |socket, _|
        status, output, error = server_ruby_client(ruby, fixture, socket, [path])
        status.should eq(0)
        error.should be_empty
        result = JSON.parse(output)
        result["exit_code"].as_i.should eq(1)
        daemon_codes = result["methods"].as_a.map { |method| method["codes"].as_a.map(&.as_s) }

        cli_output = IO::Memory.new
        code = Tartan::CLI.run(["verify", path, "--format", "json"], cli_output, IO::Memory.new)
        code.should eq(1)
        cli_codes = cli_output.to_s.lines.map { |line| JSON.parse(line)["diagnostics"].as_a.map(&.["code"].as_s) }
        daemon_codes.should eq(cli_codes)
      end
    end
  end

  it "answers verify_method with one method's report and types" do
    with_server_source("class Calc\n  def wrong : String\n    1 + 2\n  end\n\n  def right : Int32\n    1 + 2\n  end\nend\n") do |path|
      request = {
        "jsonrpc" => "2.0", "id" => 3, "method" => "verify_method",
        "params" => {"path" => path, "symbol" => "Calc#wrong"},
      }.to_json
      response = server_json(request)
      result = response["result"]
      reports = result["reports"].as_a

      reports.size.should eq(1)
      reports.first["symbol"].as_s.should eq("Calc#wrong")
      reports.first["types"]["return_type"]["kind"].as_s.should eq("string")
      reports.first["types"]["inferred_return_type"]["kind"].as_s.should eq("int")
      result["exit_code"].as_i.should eq(1)
    end
  end

  it "answers infer_method without running Lean" do
    with_server_source("class Calc\n  def self.build(label : String) : String\n    label\n  end\nend\n") do |path|
      request = {
        "jsonrpc" => "2.0", "id" => 4, "method" => "infer_method",
        "params" => {"path" => path, "symbol" => "Calc.build"},
      }.to_json
      response = server_json(request)
      result = response["result"]

      result["symbol"].as_s.should eq("Calc.build")
      result["types"]["params"].as_a.first["name"].as_s.should eq("label")
      result["types"]["inferred_return_type"]["kind"].as_s.should eq("string")
    end
  end

  it "rejects verify_method and infer_method requests for unknown methods" do
    with_server_source("def known : Int32\n  1\nend\n") do |path|
      verify = server_json({
        "jsonrpc" => "2.0", "id" => 5, "method" => "verify_method",
        "params" => {"path" => path, "symbol" => "missing"},
      }.to_json)
      verify["error"]["code"].as_i.should eq(-32602)
      verify["error"]["message"].as_s.should contain("no method missing")

      infer = server_json({
        "jsonrpc" => "2.0", "id" => 6, "method" => "infer_method",
        "params" => {"path" => path, "symbol" => "missing"},
      }.to_json)
      infer["error"]["code"].as_i.should eq(-32602)

      no_symbol = server_json({"jsonrpc" => "2.0", "id" => 7, "method" => "infer_method", "params" => {"path" => path}}.to_json)
      no_symbol["error"]["code"].as_i.should eq(-32602)
    end
  end

  it "marks methods observed when the request names a runtime report" do
    with_server_source("class Calc\n  def wrong : String\n    1 + 2\n  end\n\n  def right : Int32\n    1 + 2\n  end\nend\n") do |path|
      with_runtime_report({"Calc#wrong" => 3, "Calc#right" => 0}) do |report_path|
        response = server_json({
          "jsonrpc" => "2.0", "id" => 8, "method" => "verify",
          "params" => {"path" => path, "runtime_report" => report_path},
        }.to_json)
        result = response["result"]
        reports = result["reports"].as_a

        wrong = reports.find! { |entry| entry["symbol"].as_s == "Calc#wrong" }
        wrong["report"]["observed"].as_bool.should be_true
        right = reports.find! { |entry| entry["symbol"].as_s == "Calc#right" }
        right["report"]["observed"].as_bool.should be_false

        method = server_json({
          "jsonrpc" => "2.0", "id" => 9, "method" => "verify_method",
          "params" => {"path" => path, "symbol" => "Calc#right", "runtime_report" => report_path},
        }.to_json)
        method["result"]["reports"].as_a.first["report"]["observed"].as_bool.should be_false
      end
    end
  end

  it "leaves observed out of reports when no runtime report is sent" do
    with_server_source("def wrong : String\n  1 + 2\nend\n") do |path|
      response = server_json(server_verify_request(path))

      response["result"]["reports"].as_a.first["report"]["observed"]?.should be_nil
    end
  end

  it "reuses a parsed runtime report until the file changes" do
    with_server_source("class Calc\n  def wrong : String\n    1 + 2\n  end\nend\n") do |path|
      with_runtime_report({"Calc#wrong" => 3}) do |report_path|
        first = server_json({
          "jsonrpc" => "2.0", "id" => 12, "method" => "verify",
          "params" => {"path" => path, "runtime_report" => report_path},
        }.to_json)
        first["result"]["reports"].as_a.first["report"]["observed"].as_bool.should be_true

        # An unreadable file still hits the stamp cache, so a second request did
        # not parse the report again.
        File.chmod(report_path, 0o000)
        cached = server_json({
          "jsonrpc" => "2.0", "id" => 13, "method" => "verify",
          "params" => {"path" => path, "runtime_report" => report_path},
        }.to_json)
        cached["result"]["reports"].as_a.first["report"]["observed"].as_bool.should be_true

        File.chmod(report_path, 0o644)
        File.write(report_path, runtime_report_json({"Calc#wrong" => 0}))
        fresh = server_json({
          "jsonrpc" => "2.0", "id" => 14, "method" => "verify",
          "params" => {"path" => path, "runtime_report" => report_path},
        }.to_json)
        fresh["result"]["reports"].as_a.first["report"]["observed"].as_bool.should be_false
      end
    end
  end

  it "rejects a runtime report the daemon cannot read or parse" do
    missing = server_json({
      "jsonrpc" => "2.0", "id" => 10, "method" => "verify",
      "params" => {"path" => "/nonexistent/sample.cr", "runtime_report" => "/nonexistent/runtime.json"},
    }.to_json)
    missing["error"]["code"].as_i.should eq(-32602)
    missing["error"]["message"].as_s.should contain("runtime_report")

    bad = File.tempname("tartan-runtime") + ".json"
    File.write(bad, "{not json")
    begin
      response = server_json({
        "jsonrpc" => "2.0", "id" => 11, "method" => "verify",
        "params" => {"path" => "/nonexistent/sample.cr", "runtime_report" => bad},
      }.to_json)
      response["error"]["code"].as_i.should eq(-32602)
    ensure
      File.delete(bad)
    end
  end

  it "takes a repeated verification from the cache" do
    with_server_cache do |workspace, counter|
      with_server_source("def refl : Int32\n  1 + 2\nend\n") do |path|
        with_daemon(workspace) do |socket_path, _|
          client = UNIXSocket.new(socket_path)
          first = JSON.parse(server_ask(client, server_verify_request(path, 1)))
          second = JSON.parse(server_ask(client, server_verify_request(path, 2)))
          client.close

          first["result"]["reports"].as_a.first["report"]["verdict"].as_s.should eq("proven")
          second["result"]["reports"].as_a.first["report"].should eq(first["result"]["reports"].as_a.first["report"])
          server_lake_runs(counter).should eq(1)
        end
      end
    end
  end
end
