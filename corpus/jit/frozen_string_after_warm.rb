# A string is mutated in a warm loop, then a frozen one arrives.
def shout(text)
  text << "!"
  text
end

buffer = +"hi"
10.times { shout(buffer) }
locked = +"locked"
locked.freeze
begin
  shout(locked)
rescue FrozenError => e
  e.class
end
