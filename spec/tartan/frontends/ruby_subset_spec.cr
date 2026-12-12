require "../../spec_helper"

# The map of what the Ruby frontend translates.  These examples exist so the
# remainder is a fact rather than a result of running a file and reading the
# cutoffs: they fail when a prism release adds a node nobody decided about.
private def subset_adapter_source : String
  File.read(File.join(__DIR__, "../../../src/tartan/frontends/ruby/adapter.cr"))
end

private def subset_handled : Set(String)
  Tartan::Frontends::Ruby::Subset.handled(subset_adapter_source)
end

describe Tartan::Frontends::Ruby::Subset do
  it "accounts for every node type prism can produce" do
    types = Tartan::Frontends::Ruby::Subset.node_types
    covered = subset_handled.map(&.to_s) | Tartan::Frontends::Ruby::Subset::UNSUPPORTED.keys

    types.size.should eq(152)
    (types - covered).should be_empty
  end

  it "keeps the list in step with the adapter and with prism" do
    handled = subset_handled
    types = Tartan::Frontends::Ruby::Subset.node_types
    known, unknown = Tartan::Frontends::Ruby::Subset::UNSUPPORTED.keys.partition { |name| types.includes?(name) }
    stale, _current = known.partition { |name| handled.includes?(name) }

    unknown.should be_empty
    stale.should be_empty
  end

  it "names the construct rather than the node" do
    reason = Tartan::Frontends::Ruby::Subset.reason("MultiTargetNode")

    reason.should eq("a nested or splatted assignment target is not modelled")
    reason.should_not contain("MultiTargetNode")
  end

  it "has a reason for a node nobody decided about yet" do
    Tartan::Frontends::Ruby::Subset.reason("SomeFutureNode").should eq("SomeFutureNode is not translated yet")
  end
end
