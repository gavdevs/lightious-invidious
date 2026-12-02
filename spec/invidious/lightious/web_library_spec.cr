require "spectator"
require "../../../src/invidious/lightious/web_library"

alias LightiousWebLibrary = Invidious::Lightious::WebLibrary
alias WebLibraryScope = Invidious::Lightious::WebLibrary::Scope

private record SavedChannel, ucid : String
private record SavedItem, id : String, ucid : String?

Spectator.describe Invidious::Lightious::WebLibrary do
  describe ".scope_for" do
    it "reduces saved channels and saved videos to their identifiers" do
      scope = described_class.scope_for(
        [SavedChannel.new("UC_x5XG1OV2P6uZZ5FSM9Ttw")],
        [SavedItem.new("dQw4w9WgXcQ", nil)],
      )

      expect(scope.channel_ids).to eq(Set{"UC_x5XG1OV2P6uZZ5FSM9Ttw"})
      expect(scope.saved_video_ids).to eq(Set{"dQw4w9WgXcQ"})
      expect(scope.empty?).to be_false
    end

    it "is empty for an account without a library" do
      scope = described_class.scope_for([] of SavedChannel, [] of SavedItem)

      expect(scope.empty?).to be_true
    end
  end

  describe ".allowed_channel?" do
    it "accepts only saved whole channels" do
      scope = described_class.build_scope(["UC_x5XG1OV2P6uZZ5FSM9Ttw"], [] of String)

      expect(described_class.allowed_channel?(scope, "UC_x5XG1OV2P6uZZ5FSM9Ttw")).to be_true
      expect(described_class.allowed_channel?(scope, "UC_other0000000000000000")).to be_false
      expect(described_class.allowed_channel?(WebLibraryScope.empty, "UC_x5XG1OV2P6uZZ5FSM9Ttw")).to be_false
    end
  end

  describe ".allowed_video?" do
    it "allows a video from a saved whole channel" do
      scope = described_class.build_scope(["UC_x5XG1OV2P6uZZ5FSM9Ttw"], [] of String)

      expect(described_class.allowed_video?(scope, "UC_x5XG1OV2P6uZZ5FSM9Ttw", "dQw4w9WgXcQ")).to be_true
    end

    it "allows an explicitly saved video from an unsaved channel" do
      scope = described_class.build_scope([] of String, ["dQw4w9WgXcQ"])

      expect(described_class.allowed_video?(scope, "UC_other0000000000000000", "dQw4w9WgXcQ")).to be_true
      expect(described_class.allowed_video?(scope, nil, "dQw4w9WgXcQ")).to be_true
    end

    it "denies foreign videos, unknown channel IDs, and an empty library" do
      scope = described_class.build_scope(["UC_x5XG1OV2P6uZZ5FSM9Ttw"], ["dQw4w9WgXcQ"])

      expect(described_class.allowed_video?(scope, "UC_other0000000000000000", "aaaaaaaaaaa")).to be_false
      expect(described_class.allowed_video?(scope, nil, "aaaaaaaaaaa")).to be_false
      expect(described_class.allowed_video?(WebLibraryScope.empty, "UC_x5XG1OV2P6uZZ5FSM9Ttw", "dQw4w9WgXcQ")).to be_false
    end
  end

  describe ".keep_search_video?" do
    it "keeps only videos the library grants, including the explicit override" do
      scope = described_class.build_scope(["UC_x5XG1OV2P6uZZ5FSM9Ttw"], ["dQw4w9WgXcQ"])

      expect(described_class.keep_search_video?(scope, "UC_x5XG1OV2P6uZZ5FSM9Ttw", "aaaaaaaaaaa")).to be_true
      expect(described_class.keep_search_video?(scope, "UC_other0000000000000000", "dQw4w9WgXcQ")).to be_true
      expect(described_class.keep_search_video?(scope, "UC_other0000000000000000", "aaaaaaaaaaa")).to be_false
    end
  end

  describe ".validate" do
    it "accepts web_library only with Lightious enabled and lockdown disabled" do
      expect(described_class.validate(enabled: true, lockdown: false, web_library: true)).to be_nil
      expect(described_class.validate(enabled: true, lockdown: false, web_library: false)).to be_nil
      expect(described_class.validate(enabled: false, lockdown: true, web_library: false)).to be_nil
    end

    it "rejects web_library without Lightious" do
      message = described_class.validate(enabled: false, lockdown: false, web_library: true)

      expect(message).to_not be_nil
      expect(message.to_s).to contain("'lightious.enabled: true'")
    end

    it "rejects web_library with lockdown, which cannot route the web UI" do
      message = described_class.validate(enabled: true, lockdown: true, web_library: true)

      expect(message).to_not be_nil
      expect(message.to_s).to contain("'lightious.lockdown: false'")
    end
  end

  describe ".denied_browser_path?" do
    it "hides trending, popular, and hashtag discovery" do
      {"/feed/trending", "/feed/trending/", "/feed/popular", "/hashtag/linux"}.each do |path|
        expect(described_class.denied_browser_path?(path)).to be_true
      end
    end

    it "leaves library, search, and watch paths alone" do
      {"/", "/feed/subscriptions", "/search", "/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw", "/watch"}.each do |path|
        expect(described_class.denied_browser_path?(path)).to be_false
      end
    end
  end

  describe ".allowed_api_path?" do
    it "allows the account's own data, health, and entity routes" do
      {
        {"GET", "/api/v1/auth/preferences"},
        {"POST", "/api/v1/auth/history/dQw4w9WgXcQ"},
        {"DELETE", "/api/v1/auth/playlists/IVaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/videos/0"},
        {"GET", "/api/v1/stats"},
        {"GET", "/api/v1/videos/dQw4w9WgXcQ"},
        {"GET", "/api/v1/comments/dQw4w9WgXcQ"},
        {"GET", "/api/v1/captions/dQw4w9WgXcQ"},
        {"GET", "/api/v1/channels/UC_x5XG1OV2P6uZZ5FSM9Ttw"},
        {"GET", "/api/v1/channels/UC_x5XG1OV2P6uZZ5FSM9Ttw/videos"},
        {"GET", "/api/v1/channels/UC_x5XG1OV2P6uZZ5FSM9Ttw/community"},
        {"GET", "/api/v1/channels/UC_x5XG1OV2P6uZZ5FSM9Ttw/search"},
        {"GET", "/api/v1/channels/UC_x5XG1OV2P6uZZ5FSM9Ttw/latest"},
        {"GET", "/api/v1/playlists/IVaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},
      }.each do |method, path|
        expect(described_class.allowed_api_path?(method, path)).to be_true
      end
    end

    it "denies discovery, other entities, and every unwritten route by default" do
      {
        {"GET", "/api/v1/search"},
        {"GET", "/api/v1/search/suggestions"},
        {"GET", "/api/v1/trending"},
        {"GET", "/api/v1/popular"},
        {"GET", "/api/v1/hashtag/linux"},
        {"GET", "/api/v1/post/abc"},
        {"GET", "/api/v1/clips/abc"},
        {"GET", "/api/v1/transcripts/dQw4w9WgXcQ"},
        {"GET", "/api/v1/storyboards/dQw4w9WgXcQ"},
        {"GET", "/api/v1/annotations/dQw4w9WgXcQ"},
        {"GET", "/api/v1/resolveurl"},
        {"GET", "/api/v1/mixes/RDabc"},
        {"GET", "/api/v1/playlists/PLaaaaaaaaaaaaaaaaaaaaaaa"},
        {"POST", "/api/v1/videos/dQw4w9WgXcQ"},
        {"GET", "/api/v1/channels/UC_x5XG1OV2P6uZZ5FSM9Ttw/community/comments"},
        {"GET", "/api/v1/channels/UC_x5XG1OV2P6uZZ5FSM9Ttw/future-tab"},
        {"GET", "/api/v1/future-route"},
      }.each do |method, path|
        expect(described_class.allowed_api_path?(method, path)).to be_false
      end
    end
  end

  describe ".requires_sign_in?" do
    it "covers the library, search, and entity browser routes" do
      {"/", "/feed/subscriptions", "/search", "/results", "/watch", "/embed/dQw4w9WgXcQ",
       "/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw", "/c/LinusTechTips", "/@LinusTechTips",
       "/watch/dQw4w9WgXcQ", "/shorts/dQw4w9WgXcQ"}.each do |path|
        expect(described_class.requires_sign_in?("GET", path)).to be_true
      end
    end

    it "leaves login, assets, preferences, and mutations to their own routes" do
      {
        {"GET", "/login"},
        {"GET", "/preferences"},
        {"GET", "/vi/dQw4w9WgXcQ/mqdefault.jpg"},
        {"POST", "/watch_ajax"},
        {"GET", "/lightious/library"},
      }.each do |method, path|
        expect(described_class.requires_sign_in?(method, path)).to be_false
      end
    end
  end
end
