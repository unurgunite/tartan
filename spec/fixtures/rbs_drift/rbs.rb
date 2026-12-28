require 'rbs'
RBS::Parser.parse_signature("class Foo\n  def bar: (Integer) -> String\nend\n")
