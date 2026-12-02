class LightiousWebLibraryHandler < Kemal::Handler
  def call(env)
    return call_next env unless CONFIG.lightious.enabled && CONFIG.lightious.web_library

    path = env.request.path

    if Invidious::Lightious::WebLibrary.denied_browser_path?(path)
      return hide_route env, json: false
    end

    if path == "/api/v1" || path.starts_with?("/api/v1/")
      unless Invidious::Lightious::WebLibrary.allowed_api_path?(env.request.method, path)
        return hide_route env, json: true
      end
    end

    call_next env
  end

  # Same shape as the lockdown handler: a plain, uncacheable 404 rather than a
  # redirect, so a hidden route is indistinguishable from one that never
  # existed on this instance.
  private def hide_route(env, json : Bool)
    env.response.status_code = 404
    env.response.headers["Cache-Control"] = "no-store"
    env.response.headers["X-Robots-Tag"] = "noindex, nofollow"

    unless env.request.method == "HEAD"
      if json
        env.response.content_type = "application/json"
        env.response.print({"error" => "Not found."}.to_json)
      else
        env.response.content_type = "text/plain; charset=utf-8"
        env.response.print("Not found.")
      end
    end

    env.response.close
  end
end
