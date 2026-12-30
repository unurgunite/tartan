require "regexp_parser"
r = Regexp::Parser.parse("a(b|c)+d")
r.dup; r.expressions; r.capturing?; r.text
Regexp::Scanner.scan("a+")
Regexp::Parser.parse("\\d{2,3}")
r.captures rescue nil
Regexp::Parser.parse("a").to_s
puts "ok"
