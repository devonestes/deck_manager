defmodule DoppelgangWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :put_root_layout, html: {DoppelgangWeb.Layouts, :root}
    plug :protect_from_forgery
  end

  scope "/", DoppelgangWeb do
    pipe_through :browser

    live "/", HomeLive
    live "/draft", DraftLive
    live "/build", BuildLive
    live "/game", GameLive
  end
end
