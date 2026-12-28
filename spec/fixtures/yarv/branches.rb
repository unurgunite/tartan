class Branchy
  def pick(x)
    if x
      1 + 1
    else
      2 + 2
    end
  end

  def assign_if(x)
    y = 0
    if x
      y = 1 + 1
    end
    y + 1
  end
end
