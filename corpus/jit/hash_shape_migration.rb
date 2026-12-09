# A hash is read with symbol keys, then grows a string key.
def probe(hash)
  hash[:a]
end

table = { a: 1 }
10.times { probe(table) }
table["a"] = 2
[probe(table), table.size]
