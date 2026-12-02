require "./web_library"
require "./web_library_feed"
require "./shorts_policy"

# Database- and YouTube-facing glue for `lightious.web_library`. Everything that
# needs I/O lives here so `WebLibrary` itself stays pure and the route hooks stay
# a few lines each.
#
# Authorization is always decided from metadata a route already has, or from the
# video cache row Invidious wrote when the video was last fetched. No route adds
# a YouTube request just to authorize a library video.
module Invidious::Lightious::WebLibraryAccess
  extend self

  FEED_CACHE = Invidious::Lightious::ChannelFeed::RecentCache.new

  # True only for the library-only web UI. Callers must not use this as a
  # substitute for the lockdown handler's own policy.
  def web_library? : Bool
    CONFIG.lightious.enabled && CONFIG.lightious.web_library
  end

  # The signed-in account's library. A profile is provisioned on first use so
  # the web UI and a freshly paired phone observe the same, single library.
  def profile_for(user : Invidious::User) : Invidious::Database::Lightious::Profile
    Invidious::Database::Lightious.ensure_profile(
      user.email,
      Random::Secure.hex(16),
      Time.utc,
    )
  end

  # Read-only: a request that merely authorizes an entity must not create a
  # profile row. An account without a profile simply has an empty library.
  def scope_for(user : Invidious::User) : Invidious::Lightious::WebLibrary::Scope
    profile = Invidious::Database::Lightious.profile_for_account(user.email)
    return Invidious::Lightious::WebLibrary::Scope.empty unless profile

    Invidious::Lightious::WebLibrary.build_scope(
      Invidious::Database::Lightious.channels_for_profile(profile.id).map(&.ucid),
      Invidious::Database::Lightious.visible_items_for_profile(profile.id).map(&.video_id),
    )
  end

  # Cached video metadata only; never triggers a YouTube request. The
  # process-local grant memory is consulted only when the row is absent.
  def cached_video_ucid(video_id : String) : String?
    Invidious::Database::Videos.select(video_id).try(&.ucid) ||
      Invidious::Lightious::WebLibraryGrants.ucid_for(video_id)
  rescue DB::Error
    Invidious::Lightious::WebLibraryGrants.ucid_for(video_id)
  end

  # A route that already fetched authoritative metadata records it, so the
  # media sub-requests rendered from that page can authorize without I/O.
  def remember_grant(video_id : String, ucid : String) : Nil
    Invidious::Lightious::WebLibraryGrants.remember(video_id, ucid)
  end

  def allowed_video?(scope : Invidious::Lightious::WebLibrary::Scope, video_id : String, ucid : String? = nil) : Bool
    return Invidious::Lightious::WebLibrary.allowed_video?(scope, ucid || cached_video_ucid(video_id), video_id)
  end

  # The signed-in account's scope for this request. Requests without a browser
  # session fail closed: a token-authenticated API client has no Lightious
  # profile in this fork, and the device API uses its own namespace.
  def request_scope(env : HTTP::Server::Context) : Invidious::Lightious::WebLibrary::Scope
    user = env.get?("user").try &.as(Invidious::User)
    return Invidious::Lightious::WebLibrary::Scope.empty unless user

    scope_for(user)
  end

  # Remembers the grant only after it is allowed, so a denied video can never
  # seed the memory with a channel that would later authorize it elsewhere.
  def request_allows_video?(env : HTTP::Server::Context, video_id : String, ucid : String? = nil) : Bool
    return true unless web_library?

    allowed = allowed_video?(request_scope(env), video_id, ucid)
    remember_grant(video_id, ucid) if allowed && ucid
    allowed
  end

  def request_allows_channel?(env : HTTP::Server::Context, ucid : String) : Bool
    return true unless web_library?

    Invidious::Lightious::WebLibrary.allowed_channel?(request_scope(env), ucid)
  end

  # Feed result plus the explicitly saved videos that head the home page.
  record HomeFeed,
    entries : Array(Invidious::Lightious::ChannelFeed::Entry),
    saved_items : Array(Invidious::Database::Lightious::Item),
    failed_channel_ids : Array(String)

  def home_feed_for(profile : Invidious::Database::Lightious::Profile) : HomeFeed
    channel_ids = Invidious::Database::Lightious.channels_for_profile(profile.id).map(&.ucid)
    blocked_video_ids = Invidious::Database::Lightious.blocked_video_ids_for_profile(profile.id)
    saved_items = Invidious::Database::Lightious.visible_items_for_profile(profile.id)
    result = Invidious::Lightious::WebLibraryFeed.build(
      channel_ids,
      profile.channel_feed_limit,
      ->(ucid : String) { recent_channel_entries(ucid) },
      blocked_video_ids: blocked_video_ids,
    )
    HomeFeed.new(result.entries, saved_items, result.failed_channel_ids)
  end

  # One channel's newest eligible entries. The first uploads/streams pages are
  # enough for a three-item window; older items stay on the channel page.
  def recent_channel_entries(ucid : String) : Array(Invidious::Lightious::ChannelFeed::Entry)
    if cached = FEED_CACHE.get(ucid)
      return cached
    end

    channel = get_about_info(ucid)
    pages = if channel.is_age_gated
              [
                recent_playlist_entries(channel, "UULF"),
                recent_playlist_entries(channel, "UULV"),
              ]
            else
              sources = [] of Array(Invidious::Lightious::ChannelFeed::Entry)
              sources << recent_tab_entries(channel, "videos") if channel.tabs.includes?("videos")
              sources << recent_tab_entries(channel, "streams") if channel.tabs.includes?("streams")
              sources.map { |page| Invidious::Lightious::ChannelFeed.newest_source(page) }
            end
    entries = Invidious::Lightious::ChannelFeed.merge(pages, preserve_order: true)
    FEED_CACHE.put(ucid, entries)
    entries
  end

  private def recent_tab_entries(channel : AboutChannel, source : String) : Array(Invidious::Lightious::ChannelFeed::Entry)
    items, _continuation = case source
                           when "streams"
                             Invidious::Channel::Tabs.get_livestreams(channel, sort_by: "newest")
                           else
                             Invidious::Channel::Tabs.get_videos(channel, sort_by: "newest")
                           end
    items.compact_map do |item|
      next unless item.is_a?(SearchVideo)
      next unless item.ucid == channel.ucid
      next if Invidious::Lightious::ShortsPolicy.short?(item)
      entry_for(item)
    end
  end

  # Age-gated channels expose their uploads only through playlists. Playlist
  # metadata cannot mark Shorts, so those channels contribute their bounded
  # head as-is rather than resolving every candidate against YouTube.
  private def recent_playlist_entries(channel : AboutChannel, playlist_prefix : String) : Array(Invidious::Lightious::ChannelFeed::Entry)
    playlist = get_playlist(channel.ucid.sub("UC", playlist_prefix))
    items = get_playlist_videos(playlist, offset: 0)
      .first(Invidious::Lightious::ChannelFeed::PER_SOURCE_PAGE_SIZE)
    items.compact_map do |item|
      next unless item.is_a?(PlaylistVideo)
      next unless item.ucid == channel.ucid
      entry_for(item)
    end
  rescue InfoException
    [] of Invidious::Lightious::ChannelFeed::Entry
  end

  private def entry_for(item : SearchVideo) : Invidious::Lightious::ChannelFeed::Entry
    Invidious::Lightious::ChannelFeed::Entry.new(
      id: item.id,
      title: item.title,
      author: item.author,
      author_id: item.ucid,
      published: item.published,
      views: item.views,
      length_seconds: item.length_seconds,
      premiere_timestamp: item.premiere_timestamp,
      live_now: item.badges.live_now?,
    )
  end

  private def entry_for(item : PlaylistVideo) : Invidious::Lightious::ChannelFeed::Entry
    Invidious::Lightious::ChannelFeed::Entry.new(
      id: item.id,
      title: item.title,
      author: item.author,
      author_id: item.ucid,
      published: item.published,
      views: 0_i64,
      length_seconds: item.length_seconds,
      premiere_timestamp: nil,
      live_now: item.live_now,
    )
  end

  # `components/item` renders SearchVideo; feed entries and saved rows are
  # projected onto it so the standard card markup is reused unchanged.
  def card_for(entry : Invidious::Lightious::ChannelFeed::Entry) : SearchVideo
    SearchVideo.new({
      title:              entry.title,
      id:                 entry.id,
      author:             entry.author,
      ucid:               entry.author_id,
      published:          entry.published,
      views:              entry.views,
      description_html:   "",
      length_seconds:     entry.length_seconds,
      premiere_timestamp: entry.premiere_timestamp,
      author_verified:    false,
      author_thumbnail:   nil,
      badges:             entry.live_now ? VideoBadges::LiveNow : VideoBadges::None,
    })
  end

  def card_for(item : Invidious::Database::Lightious::Item) : SearchVideo
    SearchVideo.new({
      title:              item.title,
      id:                 item.video_id,
      author:             item.author,
      ucid:               item.author_ucid.to_s,
      published:          item.added_at,
      views:              0_i64,
      description_html:   "",
      length_seconds:     item.length_seconds.to_i32,
      premiere_timestamp: nil,
      author_verified:    false,
      author_thumbnail:   nil,
      badges:             VideoBadges::None,
    })
  end
end
