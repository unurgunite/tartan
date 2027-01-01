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

  def from_local_chain(flag)
    value = maybe_value(flag)
    other = value
    other
  end

  def from_local_literal
    value = nil
    value
  end

  def reassigned_clean
    value = nil
    value = "ok"
    value
  end
end
