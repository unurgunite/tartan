class Limits
  def loop_sum(n)
    i = 0
    while i < n
      i = i + 1
    end
    i
  end

  def until_sum(n)
    i = 0
    until i >= n
      i = i + 1
    end
    i
  end

  def rescue_path(x)
    begin
      1 / x
    rescue ZeroDivisionError
      -1
    end
  end

  def nested_loop(n)
    i = 0
    while i < n
      while i < 2
        i = i + 1
      end
      i = i + 1
    end
    i
  end

  def break_loop(n)
    i = 0
    while i < n
      break if i > 3
      i = i + 1
    end
    i
  end
end
