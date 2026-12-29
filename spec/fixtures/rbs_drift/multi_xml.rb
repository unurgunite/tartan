# Exercises the multi_xml API paths whose signatures drift from the implementation.
require 'multi_xml'

MultiXML.parse('<a><b>1</b></a>')
MultiXML.parse('<a nil="true"/>')

# `empty_value?` is declared `-> bool` but returns nil for a non-nil-flagged hash
# with a falsy type.
MultiXML::Helpers.empty_value?({}, nil)
MultiXML::Helpers.empty_value?({ 'a' => 1 }, nil)
MultiXML::Helpers.empty_value?({ 'nil' => 'true' }, nil)
