class Uses
  def good(calc)
    calc.add(1)
  end

  def bad(calc)
    calc.add("s")
  end

  def ambiguous(thing)
    thing.add(1)
  end
end
