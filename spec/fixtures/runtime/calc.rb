class Calc
  def echo(x)
    x
  end

  def build
    ["a", "b"]
  end

  def mixed
    ["a", 1]
  end

  def widened
    1
  end

  def empty
    []
  end

  def labeled(x:, prefix: '>')
    "#{prefix}#{x}"
  end

  def collect(*items)
    items.join
  end

  def with_block(&block)
    block.call.to_s
  end

  def custom
    Set.new(["a"])
  end

  def early(x)
    return if x
    1
  end

  def failing
    raise "boom"
  end
end

class Dynamic
  define_method(:later) { |x| x }
end
