# An ivar is added to an object whose shape was already cached.
class Node
  def initialize
    @first = 1
  end

  def total
    @first
  end
end

node = Node.new
10.times { node.total }
node.instance_variable_set(:@second, 2)
node.total
