require "rake"
Rake::TaskManager.record_task_metadata = true
Rake::Task.define_task(:test) { }
Rake::FileList.new("*.rb", "*.txt").existing
Rake::FileList.new(["a.rb", "b.rb"]).to_a
Rake::TaskArguments.new([:a, :b], [1, 2]).to_hash
Rake::Version.new("1.2.3") rescue nil
Rake::Task["test"].reenable
Rake::Task.task_defined?(:test)
puts "ok"
