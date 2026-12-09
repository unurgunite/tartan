# A warmed method sees one Object Shape, then the ivar changes type.
class Box
  def initialize(value)
    @value = value
  end

  def mutate(value)
    @value = value
  end

  def compute
    @value + 10
  end
end

box = Box.new(1)
10.times { box.compute }
box.mutate("str")
begin
  box.compute
rescue TypeError => e
  e.class
end
