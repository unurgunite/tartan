require "../spec_helper"

private def rbs_driver(name : String) : String
  File.read(File.join("spec", "fixtures", "rbs_drift", "#{name}.rb"))
end

describe "RBS drift runtime drivers" do
  it "exercises every entry point recorded as remaining runtime drift" do
    rbs_driver("multi_xml").should contain("MultiXML::Helpers.empty_value?")
    rbs_driver("prism").should contain("Prism.parse_file")
    rbs_driver("rbs").should contain("Gem::Requirement.create")
    rbs_driver("rbs").should contain("Gem::Requirement.new")
  end

  it "ships one driver per pinned gem" do
    %w[bigdecimal multi_xml prime prism rbs].each do |name|
      File.file?(File.join("spec", "fixtures", "rbs_drift", "#{name}.rb")).should be_true
    end
  end
end
