module Demo
  def label(value : String?) : String
    if value.nil?
      "none"
    else
      value
    end
  end

  def counter : Int32
    1 + 2
  end
end
