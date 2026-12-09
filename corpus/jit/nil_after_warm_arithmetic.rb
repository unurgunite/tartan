# A warmed ivar becomes nil before the arithmetic that assumed Integer.
class Maybe
  def initialize(value)
    @value = value
  end

  def plus(n)
    @value + n
  end

  def reset
    @value = nil
    self
  end
end

maybe = Maybe.new(5)
10.times { maybe.plus(1) }
maybe.reset
begin
  maybe.plus(1)
rescue NoMethodError, TypeError => e
  e.class
end
