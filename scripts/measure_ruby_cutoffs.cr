require "json"
require "../src/tartan"

# Translates every Ruby file under the given paths and counts the first cutoff
# of each method.  This is the frontend-only half of the Ruby cutoff ranking:
# it does not invoke Lean, so measuring a gem corpus takes seconds rather than
# a proof run per file.
paths = ARGV
abort "usage: measure_ruby_cutoffs.cr PATH..." if paths.empty?

files = [] of String
paths.each do |path|
  if File.directory?(path)
    files.concat(Dir.glob(File.join(path, "**", "*.rb")))
  elsif File.file?(path)
    files << path
  end
end
files.sort!.uniq!

reasons = Hash(String, Int32).new(0)
messages = Hash(Tuple(String, String), Int32).new(0)
file_messages = Hash(Tuple(String, String), Int32).new(0)
errors = [] of Tuple(String, String)
translated = 0
methods = 0
cutoffs = 0
file_cutoffs = 0

files.each do |file|
  result = Tartan::Frontends::Ruby::Frontend.translate(File.read(file), file)
  translated += 1
  methods += result.methods.size
  result.cutoffs.each do |cutoff|
    cutoffs += 1
    token = cutoff.reason.to_token
    reasons[token] += 1
    messages[{token, cutoff.message}] += 1
  end
  result.file_cutoffs.each do |cutoff|
    cutoffs += 1
    file_cutoffs += 1
    token = cutoff.reason.to_token
    reasons[token] += 1
    file_messages[{token, cutoff.message}] += 1
  end
rescue ex : Tartan::Frontends::Syntax::ParseError
  errors << {file, ex.message || "parse error"}
rescue ex : Tartan::Frontends::Syntax::InternalError
  errors << {file, ex.message || "internal error"}
rescue ex : Exception
  errors << {file, "#{ex.class}: #{ex.message}"}
end

ordered_messages = messages.to_a.sort_by do |(key, count)|
  {-count, key[0], key[1]}
end
ordered_file_messages = file_messages.to_a.sort_by do |(key, count)|
  {-count, key[0], key[1]}
end

json = JSON.build do |builder|
  builder.object do
    builder.field "schema_version", 1
    builder.field "files", files.size
    builder.field "translated_files", translated
    builder.field "parse_errors", errors.size
    builder.field "methods", methods
    builder.field "cutoffs", cutoffs
    builder.field "file_cutoffs", file_cutoffs
    builder.field "reasons" do
      builder.object do
        reasons.to_a.sort_by { |entry| entry[0] }.each do |token, count|
          builder.field token, count
        end
      end
    end
    builder.field "messages" do
      builder.array do
        ordered_messages.each do |(key, count)|
          builder.object do
            builder.field "reason", key[0]
            builder.field "message", key[1]
            builder.field "count", count
          end
        end
      end
    end
    builder.field "file_messages" do
      builder.array do
        ordered_file_messages.each do |(key, count)|
          builder.object do
            builder.field "reason", key[0]
            builder.field "message", key[1]
            builder.field "count", count
          end
        end
      end
    end
    builder.field "errors" do
      builder.array do
        errors.sort.each do |file, message|
          builder.object do
            builder.field "file", file
            builder.field "message", message
          end
        end
      end
    end
  end
end

puts json
