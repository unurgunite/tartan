class Money
  def add(amount)
    amount + 1
  end

  def +(other)
    Money.new
  end
end

class Counter
  def add(amount)
    amount + 1
  end
end
