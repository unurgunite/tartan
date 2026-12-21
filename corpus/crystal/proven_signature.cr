# expect: proven
module Helper
end

alias Count = Int32

class Signatures
  include Helper

  def scaled(value : Int32, factor : Int32 = 2) : Int32
    value + factor
  end

  def limited(value : Int32) : Int32
    cap : Int32 = 10
    value + cap
  end
end
