# An exception leaves compiled code and ensure still runs.
@cleanup = nil

def risky(x)
  result = x * 2
  raise "boom" if x.is_a?(Float)

  result
rescue RuntimeError
  :rescued
ensure
  @cleanup = true
end

10.times { risky(5) }
[risky(2.5), @cleanup]
