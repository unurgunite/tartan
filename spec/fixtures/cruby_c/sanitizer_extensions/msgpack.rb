# frozen_string_literal: true

# Exercises the public API of the msgpack extension.
require 'msgpack'

values = [nil, true, 1, -1, 2**40, 'string', [1, 2, 3], { 'key' => 'value' }]
values.each do |value|
  packed = MessagePack.pack(value)
  unpacked = MessagePack.unpack(packed)
  raise 'round trip mismatch' unless unpacked == value
end

buffer = MessagePack::Buffer.new
buffer << MessagePack.pack({ 'a' => [1, 2] })
raise 'buffer mismatch' unless MessagePack.unpack(buffer.read) == { 'a' => [1, 2] }
puts 'ok'
