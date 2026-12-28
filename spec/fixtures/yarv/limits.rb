class Limits
  def loop_sum(n)
    i = 0
    while i < n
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
end
