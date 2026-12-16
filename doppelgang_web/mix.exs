defmodule DoppelgangWeb.MixProject do
  use Mix.Project

  def project do
    [
      app: :doppelgang_web,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger], mod: {DoppelgangWeb.Application, []}]
  end

  defp deps do
    [
      {:doppelgang, path: "../doppelgang"},
      {:phoenix, "~> 1.7"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_html, "~> 4.1"},
      {:bandit, "~> 1.5"},
      {:jason, "~> 1.4"},
      {:req, "~> 0.5", runtime: false}
    ]
  end
end
