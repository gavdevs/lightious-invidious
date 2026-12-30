require "spectator"
require "json"
require "../../parsers_helper.cr"
require "../../../src/invidious/lightious/channel_feed"
require "../../../src/invidious/routes/api/lightious/v1"

Spectator.describe Invidious::Routes::API::Lightious::V1 do
  private def build_video(info : Hash(String, JSON::Any)) : Video
    Video.new({id: "dQw4w9WgXcQ", info: info, updated: Time.utc})
  end

  it "serves a playable video that has direct formats" do
    video = build_video({
      "title"         => JSON::Any.new("Playable"),
      "streamingData" => JSON::Any.new({
        "formats" => JSON::Any.new([
          JSON::Any.new({"url" => JSON::Any.new("/videoplayback?itag=18")}),
        ]),
      } of String => JSON::Any),
    } of String => JSON::Any)

    expect(described_class.unplayable_message(video)).to be_nil
    response = %({"formatStreams":[{"url":"/media?x=1"}],"adaptiveFormats":[]})
    expect(described_class.missing_streams?(video, response)).to be_false
  end

  it "refuses a metadata-only LOGIN_REQUIRED record" do
    video = build_video({
      "version" => JSON::Any.new(Video::SCHEMA_VERSION.to_i64),
      "reason"  => JSON::Any.new("Sign in to confirm you&#39;re not a bot"),
    } of String => JSON::Any)

    expect(described_class.unplayable_message(video)).to eq("Sign in to confirm you're not a bot")
  end

  it "prefers the subreason when YouTube supplies one" do
    video = build_video({
      "version"   => JSON::Any.new(Video::SCHEMA_VERSION.to_i64),
      "reason"    => JSON::Any.new("Sign in to confirm you&#39;re not a bot"),
      "subreason" => JSON::Any.new("This helps protect our community."),
    } of String => JSON::Any)

    expect(described_class.unplayable_message(video)).to eq("This helps protect our community.")
  end

  it "refuses a playable record with no backend formats" do
    video = build_video({
      "title"         => JSON::Any.new("SABR only"),
      "streamingData" => JSON::Any.new({} of String => JSON::Any),
    } of String => JSON::Any)

    expect(described_class.unplayable_message(video)).to eq("No playable streams for this video.")
  end

  it "refuses when protection strips every remaining format" do
    video = build_video({
      "title"         => JSON::Any.new("Audio missing"),
      "streamingData" => JSON::Any.new({
        "formats" => JSON::Any.new([
          JSON::Any.new({"url" => JSON::Any.new("/videoplayback?itag=18")}),
        ]),
      } of String => JSON::Any),
    } of String => JSON::Any)

    response = %({"formatStreams":[],"adaptiveFormats":[]})
    expect(described_class.missing_streams?(video, response)).to be_true
  end

  it "leaves an upcoming premiere's metadata shell alone" do
    future = (Time.utc + 1.day).to_rfc3339
    video = build_video({
      "title"         => JSON::Any.new("Premiere"),
      "videoType"     => JSON::Any.new("Scheduled"),
      "published"     => JSON::Any.new(future),
      "reason"        => JSON::Any.new("Premieres in 1 day"),
      "streamingData" => JSON::Any.new({} of String => JSON::Any),
    } of String => JSON::Any)

    expect(described_class.unplayable_message(video)).to be_nil
    response = %({"formatStreams":[],"adaptiveFormats":[]})
    expect(described_class.missing_streams?(video, response)).to be_false
  end
end
