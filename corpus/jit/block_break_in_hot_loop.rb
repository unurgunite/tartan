# A block returns out of its method from inside a warm loop.
def find_first(items)
  items.each { |item| return item if item > 2 }
  nil
end

10.times { find_first([1, 2, 3, 4]) }
[find_first([1, 2]), find_first([5])]
