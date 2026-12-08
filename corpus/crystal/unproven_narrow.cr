# expect: unproven
# The declared return type disagrees with the inferred one.  The emitter has no
# rule for `String` below `Int`, so the file is refused rather than proved.
def narrow : Int32
  "text"
end
