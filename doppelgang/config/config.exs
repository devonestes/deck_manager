import Config

# Tensor maths (fitting the value model, `Doppelgang.Value.Logistic`) runs on EXLA's CPU backend.
config :nx, default_backend: EXLA.Backend, default_defn_options: [compiler: EXLA]

# The same decks in every checkout, whatever is in `data/` (`Doppelgang.Trophy.decks/2`).
if config_env() == :test do
  config :doppelgang, trophy_dir: "test/fixtures/decks", discovered_dir: "test/fixtures/decks"
end
