# Exercises the prism API paths whose signatures drift from the implementation.
require 'prism'

Prism.parse('1 + 2')
Prism.parse('foo.bar(1)')
Prism.parse_file(__FILE__)
