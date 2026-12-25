defmodule DoppelgangWeb.Router do
  use Phoenix.Router
  import Phoenix.LiveView.Router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :password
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

  # With `TABLE_PASSWORD` set every page asks for it (any name will do). The pages' live connections need a token only
  # a page has.
  defp password(conn, _opts) do
    case System.get_env("TABLE_PASSWORD") do
      none when none in [nil, ""] ->
        conn

      password ->
        with {_name, given} <- Plug.BasicAuth.parse_basic_auth(conn),
             true <- Plug.Crypto.secure_compare(given, password) do
          conn
        else
          _ -> conn |> Plug.BasicAuth.request_basic_auth(realm: "Doppelgang") |> halt()
        end
    end
  end
end
