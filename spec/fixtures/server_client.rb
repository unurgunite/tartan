# A client written in Ruby, not in TARTAN: it checks files over the unix socket
# and never invokes the binary.  Prints JSON with the diagnostic codes each
# report carries, so a spec can compare them with `tartan verify --format json`.
require "json"
require "socket"

socket_path, *files = ARGV
abort "usage: server_client.rb SOCKET FILE..." if socket_path.nil? || files.empty?

requests = files.each_with_index.map do |file, index|
  {
    "jsonrpc" => "2.0",
    "id" => index + 1,
    "method" => "verify",
    "params" => { "path" => File.expand_path(file) }
  }
end
payload = requests.size == 1 ? requests.first : requests

socket = UNIXSocket.new(socket_path)
socket.puts(JSON.generate(payload))
line = socket.gets
socket.close

responses = JSON.parse(line)
responses = [responses] if responses.is_a?(Hash)
out = responses.sort_by { |response| response["id"] }.map do |response|
  result = response["result"]
  {
    "file" => result["file"],
    "exit_code" => result["exit_code"],
    "methods" => result["reports"].map do |entry|
      {
        "symbol" => entry["symbol"],
        "codes" => entry["report"]["diagnostics"].map { |d| d["code"] }
      }
    end
  }
end
puts JSON.generate(out.size == 1 ? out.first : out)
