class Counter
  @value : Int32

  def bump(step : Int32) : Int32
    @value = step
    @value + 1
  end
end
