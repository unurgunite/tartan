# frozen_string_literal: true

# Exercises the public API of the oj extension.
require 'oj'

payload = { 'name' => 'tartan', 'items' => [1, 2, { 'ok' => true }], 'nil' => nil }
text = Oj.dump(payload, mode: :compat)
raise 'dump mismatch' unless Oj.load(text, mode: :strict) == payload

Oj.load(Oj.dump([1, 2, 3]), mode: :strict) == [1, 2, 3] or raise 'array mismatch'
stream = Oj.dump({ 'a' => 1 }) + Oj.dump({ 'b' => 2 })
raise 'stream mismatch' unless stream == '{"a":1}{"b":2}'
puts 'ok'
