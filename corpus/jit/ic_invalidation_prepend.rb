# A prepended module replaces a method the call site already inlined.
class Calculator
  def value
    10
  end

  def call_value
    value + 5
  end
end

calculator = Calculator.new
10.times { calculator.call_value }
Calculator.prepend(Module.new do
  def value
    "ten"
  end
end)
begin
  calculator.call_value
rescue TypeError => e
  e.class
end
