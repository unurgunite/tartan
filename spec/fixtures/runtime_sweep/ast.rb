require "ast"
n = AST::Node.new(:send, [AST::Node.new(:int)]); n.to_ast; n.to_sexp; n.type; n.children
n.updated(:send, [AST::Node.new(:str)])
AST::Processor.new.process(n)
AST::Node.new(:foo).to_sexp_array
n.equal?(n); n.dup; n.hash
AST::Node.new(:x, [1], {a: 1}) rescue nil
puts "ok"
