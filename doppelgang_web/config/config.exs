import Config

# Runs only on this laptop (127.0.0.1).
config :doppelgang_web, DoppelgangWeb.Endpoint,
  url: [host: "localhost"],
  # `TABLE_HOST`: the name it is reached by from elsewhere, through a private connection to this laptop
  # (set `TABLE_PASSWORD` too).
  check_origin:
    ["//localhost", "//127.0.0.1"] ++
      for(host <- [System.get_env("TABLE_HOST")], host not in [nil, ""], do: "//" <> host),
  http: [ip: {127, 0, 0, 1}, port: String.to_integer(System.get_env("PORT", "4040"))],
  server: true,
  # Made fresh each start: sessions only need to last while the server runs.
  secret_key_base: Base.encode64(:crypto.strong_rand_bytes(48)),
  live_view: [signing_salt: "e5acfc5008f75509"],
  pubsub_server: DoppelgangWeb.PubSub,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [html: DoppelgangWeb.ErrorHTML], layout: false]

config :phoenix, :json_library, Jason
config :logger, level: :info

# Tests don't open the port (a table may already be running on it).
if config_env() == :test do
  config :doppelgang_web, DoppelgangWeb.Endpoint, server: false
  # Nor do they write over the draft and the game of that table.
  System.put_env("TABLE_STATE", Path.join(System.tmp_dir!(), "doppelgang_web_test_table"))
end

# Tensor maths on EXLA's CPU backend, as in `../doppelgang/config/config.exs` (a dependency's config isn't read here): in plain
# Elixir the networks are many times slower.
config :nx, default_backend: EXLA.Backend, default_defn_options: [compiler: EXLA]
