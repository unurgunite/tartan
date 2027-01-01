# frozen_string_literal: true

# Exercises the public API of the json parser and generator extensions.
require 'json'
require 'json/ext'

payload = { 'name' => 'tartan', 'count' => 3, 'tags' => %w[a b c], 'nested' => { 'ok' => true } }
text = JSON.generate(payload)
raise 'generate mismatch' unless JSON.parse(text)['name'] == 'tartan'

data = (1..200).map { |i| "value-#{i}" }
raise 'round trip mismatch' unless JSON.parse(JSON.generate(data)) == data
puts 'ok'
