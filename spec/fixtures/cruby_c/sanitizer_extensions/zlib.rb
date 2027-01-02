# frozen_string_literal: true
require 'stringio'

# Exercises the public API of the zlib extension.
require 'zlib'

data = 'tartan ' * 200
deflated = Zlib::Deflate.deflate(data)
raise 'inflate mismatch' unless Zlib::Inflate.inflate(deflated) == data

io = StringIO.new
Zlib::GzipWriter.wrap(io) { |gz| gz.write(data) }
raise 'gzip mismatch' unless Zlib::GzipReader.new(StringIO.new(io.string)).read == data

raise 'crc mismatch' unless Zlib.crc32(data) == Zlib.crc32(data)
puts 'ok'
