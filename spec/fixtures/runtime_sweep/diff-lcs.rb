require "diff/lcs"
Diff::LCS.lcs([1,2,3,4],[2,3,5])
Diff::LCS.diff("abc","abd")
Diff::LCS.sdiff([1,2],[2,3])
Diff::LCS.traverse_sequences([1,2],[1,3]) { |a| }
s = Diff::LCS::Sequence.new("abc") rescue nil
Diff::LCS::LCS.([1,2,3], [2,3,4]) rescue nil
Diff::LCS::Hunk.new([1,2],[1,3],Diff::LCS.diff([1,2],[1,3]),0,true) rescue nil
Diff::LCS.patch([1,2,3], Diff::LCS.diff([1,2,3],[1,9,3]))
puts "ok"
