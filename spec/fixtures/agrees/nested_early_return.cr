class Sample
  def nested_return(flag : Bool, other : Bool) : Int32
    return 10 if flag
    return 20 if other
    30
  end
end
