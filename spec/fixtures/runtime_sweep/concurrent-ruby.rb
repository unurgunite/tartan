require "concurrent"
c = Concurrent::AtomicFixnum.new(5); c.increment; c.decrement; c.value
Concurrent::AtomicBoolean.new(true).value
Concurrent::Map.new.tap { |m| m[:a] = 1; m[:a]; m.delete(:a) }
Concurrent::Array.new([1,2,3]).map { |x| x }
Concurrent::Future.execute { 1 + 1 }.value
Concurrent::Promise.execute { 2 }.value
Concurrent::Atom.new(1).swap { 2 }
Concurrent::Event.new.set
Concurrent::Set.new([1,2]).include?(1)
Concurrent::Hash.new.tap { |h| h[:x]=1; h[:x] }
done = Queue.new
task = Concurrent::TimerTask.new(execution_interval: 0.01, timeout_interval: 0.01) { done << true }
task.execute
done.pop
task.shutdown
puts "ok"
