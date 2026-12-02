require "./channel_feed"

# Assembles the web library home feed: a fixed recent-release window per saved
# channel, merged newest-first. The upstream fetch is injected so the assembly
# (dedupe, limits, failure reporting, deadline) is testable without YouTube.
module Invidious::Lightious::WebLibraryFeed
  extend self

  DEFAULT_CONCURRENCY = 2
  DEFAULT_TIMEOUT     = 20.seconds

  record Result,
    entries : Array(ChannelFeed::Entry),
    failed_channel_ids : Array(String)

  # `fetcher` returns one channel's eligible entries (already Shorts-filtered,
  # Shorts quarantined) or raises when that channel cannot be loaded.
  def build(
    channel_ids : Array(String),
    limit : Int32,
    fetcher : Proc(String, Array(ChannelFeed::Entry)),
    *,
    blocked_video_ids : Enumerable(String) = [] of String,
    concurrency : Int32 = DEFAULT_CONCURRENCY,
    timeout : Time::Span = DEFAULT_TIMEOUT,
    now : Time::Instant = Time.instant,
  ) : Result
    return Result.new([] of ChannelFeed::Entry, [] of String) if channel_ids.empty?

    deadline = now + timeout
    work = ::Channel(String).new(channel_ids.size)
    results = ::Channel(Tuple(String, Array(ChannelFeed::Entry)?)).new(channel_ids.size)
    channel_ids.each { |ucid| work.send(ucid) }
    work.close

    Math.min(concurrency, channel_ids.size).times do
      spawn do
        while ucid = work.receive?
          break if Time.instant >= deadline
          begin
            results.send({ucid, fetcher.call(ucid)})
          rescue
            results.send({ucid, nil})
          end
        end
      end
    end

    windows = [] of Array(ChannelFeed::Entry)
    failed_channel_ids = [] of String
    pending_channel_ids = channel_ids.dup
    until pending_channel_ids.empty?
      remaining = deadline - Time.instant
      break if remaining <= Time::Span.zero
      select
      when result = results.receive
        ucid, page = result
        pending_channel_ids.delete(ucid)
        if page
          eligible = page.reject { |entry| blocked_video_ids.includes?(entry.id) }
          windows << ChannelFeed.recent_window([eligible], limit)
        else
          failed_channel_ids << ucid
        end
      when timeout(remaining)
        break
      end
    end
    failed_channel_ids.concat(pending_channel_ids)

    Result.new(ChannelFeed.combine_recent(windows), failed_channel_ids)
  end
end
