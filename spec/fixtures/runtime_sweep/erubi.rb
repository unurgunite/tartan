require "erubi"
p = Erubi::Engine.new("hello <%= name %>"); p.src
Erubi::Engine.new("<% if true %>x<% end %>").src
Erubi.h("ad&f"); Erubi::Engine.new("<%= x %>", escape: true).src
Erubi::CaptureBlockEngine.new("<% content = capture do %>x<% end %>").src rescue nil
Erubi::Engine.new("<%= 'a' %>", bufvar: "@x").src
puts "ok"
