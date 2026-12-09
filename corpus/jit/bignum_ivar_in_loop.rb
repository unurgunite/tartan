# A warmed ivar multiplies past 62 bits, so the value becomes a Bignum.
class Accumulator
  def initialize
    @total = 1
  end

  def grow(factor)
    @total *= factor
  end
end

acc = Accumulator.new
10.times { acc.grow(2) }
[acc.grow(1 << 40), acc.grow(1 << 40)].map(&:class)
