# Exercises the rbs API paths whose signatures drift from the implementation.
require 'rbs'

RBS::Parser.parse_signature("class Foo\n  def bar: (Integer) -> String\nend\n")

# `Gem::Requirement#initialize` and `Gem::Requirement.create` declare
# `*String | Gem::Version`, while the implementation flattens array arguments.
Gem::Requirement.new('1.0')
Gem::Requirement.new(%w[1.0 2.0])
Gem::Requirement.create('1.0')
Gem::Requirement.create(%w[1.0 2.0])
