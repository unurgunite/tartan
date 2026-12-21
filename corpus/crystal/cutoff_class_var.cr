# expect: cutoff
class Settings
  def touch : Int32
    @@count = 0
    @@count += 1
  end
end
