# A superclass method is redefined while an inline cache points at the old one.
class Parent
  def value
    1
  end
end

class Child < Parent
end

child = Child.new
10.times { child.value }
class Parent
  def value
    "one"
  end
end
child.value
