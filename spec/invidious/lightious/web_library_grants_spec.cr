require "spectator"
require "../../../src/invidious/lightious/web_library_grants"
require "../../../src/invidious/lightious/web_library"

Spectator.describe Invidious::Lightious::WebLibraryGrants do
  it "returns the channel a route already observed" do
    described_class.clear
    described_class.remember("dQw4w9WgXcQ", "UC_x5XG1OV2P6uZZ5FSM9Ttw")

    expect(described_class.ucid_for("dQw4w9WgXcQ")).to eq("UC_x5XG1OV2P6uZZ5FSM9Ttw")
    expect(described_class.ucid_for("aaaaaaaaaaa")).to be_nil
  end

  it "ignores empty identifiers" do
    described_class.clear
    described_class.remember("", "UC_x5XG1OV2P6uZZ5FSM9Ttw")
    described_class.remember("dQw4w9WgXcQ", "")

    expect(described_class.ucid_for("")).to be_nil
    expect(described_class.ucid_for("dQw4w9WgXcQ")).to be_nil
  end

  it "evicts oldest entries instead of growing without bound" do
    described_class.clear
    (0...Invidious::Lightious::WebLibraryGrants::MAX_ENTRIES).each do |index|
      described_class.remember("v#{index}", "UC_#{index}")
    end
    described_class.remember("newest", "UC_newest")

    expect(described_class.ucid_for("v0")).to be_nil
    expect(described_class.ucid_for("v1")).to eq("UC_1")
    expect(described_class.ucid_for("newest")).to eq("UC_newest")
  ensure
    described_class.clear
  end
end

Spectator.describe Invidious::Lightious::WebLibrary do
  describe ".allowed_video?" do
    it "authorizes a saved video from remembered metadata only when the grant exists" do
      Invidious::Lightious::WebLibraryGrants.clear
      scope = described_class.build_scope(["UC_x5XG1OV2P6uZZ5FSM9Ttw"], [] of String)

      Invidious::Lightious::WebLibraryGrants.remember("dQw4w9WgXcQ", "UC_x5XG1OV2P6uZZ5FSM9Ttw")
      remembered = Invidious::Lightious::WebLibraryGrants.ucid_for("dQw4w9WgXcQ")

      expect(described_class.allowed_video?(scope, remembered, "dQw4w9WgXcQ")).to be_true
      expect(described_class.allowed_video?(Invidious::Lightious::WebLibrary::Scope.empty, remembered, "dQw4w9WgXcQ")).to be_false
    ensure
      Invidious::Lightious::WebLibraryGrants.clear
    end
  end
end
