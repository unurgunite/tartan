# A case expression is warmed on Integer, then sees other classes.
def classify(value)
  case value
  when Integer then :int
  when String then :str
  else :other
  end
end

10.times { classify(1) }
[classify("s"), classify(1.0), classify(nil)]
