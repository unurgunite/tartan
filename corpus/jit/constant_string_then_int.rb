# A string constant is read in a warm loop, then replaced with an Integer.
PATTERN = "abc"

def match_length(text)
  PATTERN.length + text.length
end

10.times { match_length("x") }
Object.send(:remove_const, :PATTERN)
Object.const_set(:PATTERN, 7)
begin
  match_length("x")
rescue NoMethodError, TypeError => e
  e.class
end
