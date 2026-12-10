# A guard narrows the ivar, then a call inside the branch clears it.
class Holder
  def initialize
    @value = 42
  end

  def clear!
    @value = nil
  end

  def run
    return unless @value.is_a?(Integer)

    clear!
    @value + 1
  end
end

holder = Holder.new
10.times do
  holder.instance_variable_set(:@value, 42)
  holder.run
rescue NoMethodError
  nil
end
holder.instance_variable_set(:@value, 42)
holder.run
