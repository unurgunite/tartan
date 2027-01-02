class Uses
  def good(items)
    items.each { |x| x }
  end

  def bad(items)
    items.each { |x| x }
  end

  def missing(items)
    items.each
  end

  def extra(items)
    items.size { |x| x }
  end

  def optional(items)
    items.maybe_each
  end

  def optional_block(items)
    items.maybe_each { |x| x }
  end
end
