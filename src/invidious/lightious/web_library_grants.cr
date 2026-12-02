# Bounded, in-process memory of video→channel grants observed by a route that
# already fetched the metadata.
#
# The library-only web UI authorizes media sub-requests (`/latest_version`, the
# DASH manifest) *before* they resolve anything, because with Companion present
# those routes redirect upstream and never fetch metadata locally. Their only
# evidence is the video cache row, which a region-scoped `/watch` deliberately
# does not write. Remembering the canonical channel of a video the browser was
# just allowed to play closes that gap without adding a YouTube request and
# without a schema change: entries are evicted oldest-first and are only ever
# consulted after the database row is missing.
module Invidious::Lightious::WebLibraryGrants
  extend self

  MAX_ENTRIES = 2048

  @@grants = {} of String => String
  @@mutex = Mutex.new

  def remember(video_id : String, ucid : String) : Nil
    return if video_id.empty? || ucid.empty?

    @@mutex.synchronize do
      @@grants.delete(video_id)
      if @@grants.size >= MAX_ENTRIES
        @@grants.delete(@@grants.each_key.first)
      end
      @@grants[video_id] = ucid
    end
  end

  def ucid_for(video_id : String) : String?
    @@mutex.synchronize { @@grants[video_id]? }
  end

  # Test-only: keeps specs independent of each other.
  def clear : Nil
    @@mutex.synchronize { @@grants.clear }
  end
end
