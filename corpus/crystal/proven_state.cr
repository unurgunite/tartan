# expect: proven
class State
  def store : Int32
    @count = 5
    @count
  end

  def bump(value : Int32) : Int32
    value += 2
    value
  end
end
