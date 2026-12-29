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

# No declaration gives Wallet its own +, so the compiler's ARGS_SIMPLE
# assumption stays unverified and is recorded as a cutoff.
class Wallet
  def add(amount)
    amount + 1
  end
end
