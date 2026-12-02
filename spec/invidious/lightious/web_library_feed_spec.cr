require "spectator"
require "../../../src/invidious/lightious/web_library_feed"

alias LightiousWebLibraryFeed = Invidious::Lightious::WebLibraryFeed
alias FeedEntry = Invidious::Lightious::ChannelFeed::Entry

module WebLibraryFeedSpecHelpers
  extend self

  def entry(id : String, channel : String, published : Int64) : FeedEntry
    FeedEntry.new(
      id: id,
      title: "Video #{id}",
      author: channel,
      author_id: channel,
      published: Time.unix(published),
      views: 0_i64,
      length_seconds: 60,
      premiere_timestamp: nil,
      live_now: false,
    )
  end
end

Spectator.describe Invidious::Lightious::WebLibraryFeed do
  it "returns nothing without an I/O call when no channel is saved" do
    calls = 0
    result = described_class.build(
      [] of String,
      3,
      ->(ucid : String) { calls += 1; [] of FeedEntry },
    )

    expect(result.entries).to be_empty
    expect(result.failed_channel_ids).to be_empty
    expect(calls).to eq(0)
  end

  it "keeps the per-channel window and merges newest first" do
    pages = {
      "UC_aaaaaaaaaaaaaaaaaaaaaa" => [
        WebLibraryFeedSpecHelpers.entry("aaaaaaaaaaa", "UC_aaaaaaaaaaaaaaaaaaaaaa", 500),
        WebLibraryFeedSpecHelpers.entry("bbbbbbbbbbb", "UC_aaaaaaaaaaaaaaaaaaaaaa", 400),
      ],
      "UC_bbbbbbbbbbbbbbbbbbbbbb" => [
        WebLibraryFeedSpecHelpers.entry("ccccccccccc", "UC_bbbbbbbbbbbbbbbbbbbbbb", 450),
      ],
    }

    result = described_class.build(
      pages.keys.to_a,
      2,
      ->(ucid : String) { pages[ucid] },
    )

    expect(result.entries.map(&.id)).to eq(["aaaaaaaaaaa", "ccccccccccc", "bbbbbbbbbbb"])
    expect(result.failed_channel_ids).to be_empty
  end

  it "reports a failing channel instead of presenting a partial library as empty" do
    result = described_class.build(
      ["UC_aaaaaaaaaaaaaaaaaaaaaa", "UC_bbbbbbbbbbbbbbbbbbbbbb"],
      3,
      ->(ucid : String) do
        raise "upstream unavailable" if ucid == "UC_bbbbbbbbbbbbbbbbbbbbbb"

        [WebLibraryFeedSpecHelpers.entry("aaaaaaaaaaa", ucid, 500)] of FeedEntry
      end,
    )

    expect(result.entries.map(&.id)).to eq(["aaaaaaaaaaa"])
    expect(result.failed_channel_ids).to eq(["UC_bbbbbbbbbbbbbbbbbbbbbb"])
  end

  it "drops quarantined video IDs from every window" do
    result = described_class.build(
      ["UC_aaaaaaaaaaaaaaaaaaaaaa"],
      3,
      ->(ucid : String) do
        [
          WebLibraryFeedSpecHelpers.entry("aaaaaaaaaaa", ucid, 500),
          WebLibraryFeedSpecHelpers.entry("bbbbbbbbbbb", ucid, 400),
        ] of FeedEntry
      end,
      blocked_video_ids: ["aaaaaaaaaaa"],
    )

    expect(result.entries.map(&.id)).to eq(["bbbbbbbbbbb"])
  end
end
