# Library-only web UI policy (`lightious.web_library`).
#
# This module is deliberately pure: it never touches the database, YouTube, or
# the request context. Routes and the request handler translate their own state
# into the two sets below, so every allow decision is testable without I/O and
# the web surface can only ever be as wide as the signed-in account's curated
# library.
module Invidious::Lightious::WebLibrary
  extend self

  # Routes hidden outright: they only exist to discover content outside the
  # library. `/api/v1` discovery endpoints are covered by the fail-closed API
  # allowlist instead.
  private BROWSER_DENY_PATHS    = {"/feed/trending", "/feed/popular"}
  private BROWSER_DENY_PREFIXES = {"/feed/trending/", "/feed/popular/", "/hashtag/"}

  # `/api/v1/*` is denied by default. Only the signed-in account's own data,
  # health, and entity routes that perform their own allow check are reachable.
  private API_ENTITY_PATH = /\A\/api\/v1\/(?:videos|comments|captions)\/[\w-]{11}\z/
  # Exact channel subroutes whose handlers perform the library grant check. A
  # new upstream channel subroute stays denied until it is listed here and
  # gated, which is the fail-closed property this allowlist is for.
  private API_CHANNEL_PATH          = /\A\/api\/v1\/channels\/[\w-]+(?:\/(?:latest|videos|shorts|streams|podcasts|releases|courses|playlists|community|posts|channels|search|comments))?\z/
  private API_CHANNEL_REDIRECT_PATH = /\A\/api\/v1\/channels\/comments\/[\w-]+\z/
  private API_OWN_PLAYLIST          = /\A\/api\/v1\/playlists\/IV[\w-]+\z/
  private API_AUTH_PREFIX           = "/api/v1/auth"
  private API_STATS_PATH            = "/api/v1/stats"

  # Browser routes that read the signed-in account's library. Anonymous visits
  # are redirected to the login page instead of rendering an empty library.
  private SIGN_IN_PATHS    = {"/", "/feed/subscriptions", "/search", "/results"}
  private SIGN_IN_PREFIXES = {
    "/watch/", "/embed/", "/channel/", "/c/", "/user/", "/@",
    "/live/", "/shorts/", "/w/", "/v/", "/e/",
  }

  # A curated library, reduced to the sets every decision needs.
  struct Scope
    getter channel_ids : Set(String)
    getter saved_video_ids : Set(String)

    def initialize(@channel_ids : Set(String), @saved_video_ids : Set(String))
    end

    def self.empty : self
      new(Set(String).new, Set(String).new)
    end

    def empty? : Bool
      @channel_ids.empty? && @saved_video_ids.empty?
    end
  end

  def build_scope(channel_ids : Enumerable(String), saved_video_ids : Enumerable(String)) : Scope
    Scope.new(Set(String).new(channel_ids), Set(String).new(saved_video_ids))
  end

  # Whole-channel rows expose `#ucid`; saved-video rows expose `#id`.
  def scope_for(channels : Enumerable, items : Enumerable) : Scope
    build_scope(channels.map(&.ucid), items.map(&.id))
  end

  # Validation for the configuration matrix. Returns the operator-facing error
  # message, or nil when the combination is usable.
  def validate(enabled : Bool, lockdown : Bool, web_library : Bool) : String?
    return nil unless web_library
    unless enabled
      return "Config: 'lightious.web_library' requires 'lightious.enabled: true'."
    end
    if lockdown
      return "Config: 'lightious.web_library' requires 'lightious.lockdown: false'."
    end

    nil
  end

  def allowed_channel?(scope : Scope, ucid : String) : Bool
    scope.channel_ids.includes?(ucid)
  end

  # An explicitly saved video is always allowed. Otherwise the video's canonical
  # channel must be a saved whole channel. A missing channel ID never grants
  # access to an unsaved video.
  def allowed_video?(scope : Scope, ucid : String?, video_id : String) : Bool
    return true if scope.saved_video_ids.includes?(video_id)
    return false unless channel_id = ucid

    scope.channel_ids.includes?(channel_id)
  end

  def keep_search_video?(scope : Scope, ucid : String, video_id : String) : Bool
    allowed_video?(scope, ucid, video_id)
  end

  def keep_search_channel?(scope : Scope, ucid : String) : Bool
    allowed_channel?(scope, ucid)
  end

  def denied_browser_path?(path : String) : Bool
    return true if BROWSER_DENY_PATHS.includes?(path)

    BROWSER_DENY_PREFIXES.any? { |prefix| path.starts_with?(prefix) }
  end

  # Fail closed: anything under `/api/v1/` not named here is a 404. Entity
  # routes named here still verify the library grant in the route itself.
  def allowed_api_path?(method : String, path : String) : Bool
    read_method = method == "GET" || method == "HEAD"

    return true if path == API_AUTH_PREFIX || path.starts_with?("#{API_AUTH_PREFIX}/")
    return false unless read_method
    return true if path == API_STATS_PATH
    return true if API_ENTITY_PATH.matches?(path)
    return true if API_CHANNEL_PATH.matches?(path)
    return true if API_CHANNEL_REDIRECT_PATH.matches?(path)
    return true if API_OWN_PLAYLIST.matches?(path)

    false
  end

  # Keeps only videos and channels the library grants, and drops playlists,
  # hashtags, categories, and parse-error cards: none of them can be resolved
  # without leaving the curated set.
  def filter_search(scope : Scope, items : Enumerable) : Array(SearchItem)
    kept = [] of SearchItem
    items.each do |item|
      case item
      when SearchVideo
        kept << item if keep_search_video?(scope, item.ucid, item.id)
      when SearchChannel
        kept << item if keep_search_channel?(scope, item.ucid)
      end
    end
    kept
  end

  # Browser routes that cannot be rendered without a signed-in account.
  def requires_sign_in?(method : String, path : String) : Bool
    return false unless method == "GET" || method == "HEAD"
    return true if SIGN_IN_PATHS.includes?(path)
    return true if path == "/watch"

    SIGN_IN_PREFIXES.any? { |prefix| path.starts_with?(prefix) }
  end
end
