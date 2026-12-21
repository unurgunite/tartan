class Sample
  def narrow_form(value)
    if value.is_a?(String)
      "text"
    else
      "other"
    end
  end
end
