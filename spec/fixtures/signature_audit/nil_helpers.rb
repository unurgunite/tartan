class NilHelpers
  def maybe_value(flag)
    flag ? "s" : nil
  end

  def through_helper(flag)
    maybe_value(flag)
  end

  def chain(flag)
    through_helper(flag)
  end

  def clean_helper(flag)
    flag ? "s" : "t"
  end

  def from_clean(flag)
    clean_helper(flag)
  end

  def loop_maybe(flag)
    value = "s"
    while flag
      value = nil
      flag = false
    end
    value
  end

  def rescue_maybe(flag)
    begin
      flag ? "s" : nil
    rescue
      nil
    end
  end

  def branch_maybe(flag)
    if flag
      x = "s"
    else
      x = nil
    end
    x
  end

  def unknown_call(flag)
    unknown_source(flag)
  end
end
