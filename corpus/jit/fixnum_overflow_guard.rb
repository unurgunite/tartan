# Integer arithmetic stays in the Fixnum range until it does not.
def add_step(x, y)
  x + y
end

10.times { add_step(100, 200) }
max_fixnum = (1 << 62) - 1
[add_step(max_fixnum, 1), add_step(-max_fixnum - 1, -1)].map(&:class)
