defmodule DoppelgangWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :doppelgang_web

  @session [store: :cookie, key: "_doppelgang", signing_salt: "table"]

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session]]

  plug Plug.Static, at: "/images", from: {:doppelgang_web, "priv/static/images"}
  plug Plug.Static, at: "/assets/phoenix", from: {:phoenix, "priv/static"}
  plug Plug.Static, at: "/assets/lv", from: {:phoenix_live_view, "priv/static"}

  plug Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"]
  plug Plug.Session, @session
  plug DoppelgangWeb.Router
end
