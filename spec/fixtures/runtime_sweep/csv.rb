require "csv"
CSV.parse("a,b\n1,2\n") ; CSV.parse_line("a,b,c")
CSV.parse("a,b\n1,2\n", headers: true).first["a"]
generate = CSV.generate { |c| c << [1,2]; c << ["a","b"] }
CSV.parse(generate)
CSV.read(StringIO.new("x,y\n3,4\n")) rescue nil
row = CSV::Row.new(["a","b"], [1,2]); row["a"]; row.to_h; row.fields; row.headers
tbl = CSV::Table.new([row]); tbl[0]; tbl.to_a; tbl.by_col
CSV.parse("1,2\n3,4").each { |r| }
puts "ok"
