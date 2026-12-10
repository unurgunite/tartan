# An array is appended to until it is frozen from outside.
class Mutable
  def initialize
    @items = []
  end

  def push_value(value)
    @items << value
    @items.size
  end
end

mutable = Mutable.new
10.times { mutable.push_value(3) }
mutable.instance_variable_get(:@items).freeze
begin
  mutable.push_value(4)
rescue FrozenError => e
  e.class
end
