# A constant inline cache is filled, then the constant becomes another type.
TARGET = 100

def read_target
  TARGET + 1
end

10.times { read_target }
Object.send(:remove_const, :TARGET)
Object.const_set(:TARGET, "not_an_int")
begin
  read_target
rescue TypeError => e
  e.class
end
