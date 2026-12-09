# One call site sees a monomorphic receiver, then a megamorphic one.
First = Struct.new(:x)
Second = Struct.new(:y, :x)
Third = Struct.new(:z, :y, :x)

def read_x(object)
  object.x
end

10.times { read_x(First.new(1)) }
[read_x(Second.new(0, 2)), read_x(Third.new(0, 0, 3))]
