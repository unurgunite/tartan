require "excon"
Excon::Error::Socket rescue nil
Excon::Utils.request_uri(URI("http://example.com/a")) rescue nil
Excon::Utils.query_string({a: 1}) rescue nil
Excon.new("http://example.com") rescue nil
Excon.defaults rescue nil
Excon::Headers.new({"a"=>"b"}) rescue nil
puts "ok"
