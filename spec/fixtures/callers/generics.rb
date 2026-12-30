class Holder
  def count(n)
    n
  end

  def echo(s)
    s
  end

  def accept(o)
    o
  end

  def pair(h)
    h
  end
end

class GenericsUses
  def good(holder)
    holder.count(1)
  end

  def nil_union(holder, flag)
    text = flag ? "s" : nil
    holder.echo(text)
  end

  def object_arg(holder)
    holder.accept("s")
  end

  def any_hash(holder)
    holder.pair({})
  end
end
