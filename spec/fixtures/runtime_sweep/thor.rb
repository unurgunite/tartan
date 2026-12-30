require "thor"
class Cli < Thor
  desc "hello NAME", "say hi"
  def hello(name); puts "hi #{name}"; end
  option :loud, type: :boolean
  desc "bye", "bye"
  def bye; end
end
Cli.start(["hello", "x"]) rescue nil
Cli.help rescue nil
Cli.printable_commands
Cli.help("hello") rescue nil
Thor::Shell::Basic.new.ask("x?") rescue nil
Thor::Util.snake_case("FooBar"); Thor::Util.camel_case("foo_bar")
Thor::CoreExt::HashWithIndifferentAccess.new(a: 1) rescue nil
t = Thor.new; t.class.options rescue nil
puts "ok"
