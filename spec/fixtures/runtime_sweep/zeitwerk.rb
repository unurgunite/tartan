require "zeitwerk"
loader = Zeitwerk::Loader.new
loader.push_dir("/tmp/zeitwerk_try") rescue nil
loader.tag; loader.dirs rescue nil
Zeitwerk::Registry.loaders rescue nil
loader.setup rescue nil
Zeitwerk::Loader.new.class rescue nil
puts "ok"
