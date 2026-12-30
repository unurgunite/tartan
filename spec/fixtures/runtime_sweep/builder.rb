require "builder"
x = Builder::XmlMarkup.new(indent: 2)
x.person { |p| p.name("Jim"); p.tag!("a", id: "b") }
x.target!; x.comment!("hi"); x.declare!(:target, :a); x.instruct!(:xml, version: "1.0")
Builder::XChar.unicode("abc"); Builder::XChar.encode("ä")
Builder::XmlMarkup.new.class
puts "ok"
