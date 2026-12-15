import Config

# Tensor maths (fitting the value model, `Doppelgang.Value.Logistic`) runs on EXLA's CPU backend.
config :nx, default_backend: EXLA.Backend, default_defn_options: [compiler: EXLA]
