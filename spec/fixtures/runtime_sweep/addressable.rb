require "addressable/uri"
require "addressable/template"
u = Addressable::URI.parse("http://example.com/path?a=1#f")
u.to_s; u.host; u.path; u.query; u.normalized_host
Addressable::URI.parse("http://example.com/a b").normalize.to_s
Addressable::URI.convert_path("http://x/").to_s
Addressable::IDNA.to_ascii("münchen.example"); Addressable::IDNA.to_unicode("xn--mnchen-3ya.example")
t = Addressable::Template.new("http://example.com/{a}/{b}")
t.expand({"a"=>"1","b"=>"2"}).to_s
t.match("http://example.com/1/2")&.variables
puts "ok"
