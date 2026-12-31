class NilCall
  def maybe_value(flag)
    flag ? "s" : nil
  end

  def from_call(flag)
    if flag
      maybe_value(flag)
    else
      "ok"
    end
  end

  def from_unknown(flag)
    if flag
      nil
    else
      unknown_source
    end
  end

  def from_or(flag)
    maybe_value(flag) || "ok"
  end

  def from_var(value)
    value
  end

  def explicit
    nil
  end
end
