# expect: proven
def label(value : String?) : String
  if value.nil?
    "none"
  else
    value
  end
end
