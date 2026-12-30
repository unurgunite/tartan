require "rack"
env = Rack::MockRequest.env_for("/path?a=1")
Rack::Request.new(env).path_info
Rack::Response.new(["a"], 200, {"content-type" => "text/plain"}).finish
Rack::Utils.parse_query("a=1&b=2"); Rack::Utils.build_query(a: 1); Rack::Utils.escape_html("<a>")
Rack::Lint.new(Rack::ContentLength.new(->(e) { [200, {}, ["hi"]] })).call(env) rescue nil
Rack::MediaType.type("text/html; charset=utf-8")
Rack::Utils.status_code(:ok)
Rack::Headers.new({"a" => "b"}) rescue nil
puts "ok"
