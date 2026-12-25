defmodule Doppelgang.MixProject do
  use Mix.Project

  def project do
    [
      app: :doppelgang,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      aliases: ["test.all": &test_all/1]
    ]
  end

  def cli, do: [preferred_envs: ["test.all": :test]]

  # The slow tests load many networks at once: `Doppelgang.Roomy` (not compiled yet when this file is read).
  defp test_all(args) do
    {_, status} =
      System.cmd("mix", ["test", "--include", "slow" | args],
        env: [{"ELIXIR_ERL_OPTIONS", "+MIscs 8192"}, {"MIX_ENV", "test"}],
        into: IO.stream(),
        stderr_to_stdout: true
      )

    if status != 0, do: exit({:shutdown, status})
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # Fitting the value model (`Doppelgang.Value`); EXLA compiles it for the CPU.
      {:nx, "~> 0.9"},
      {:exla, "~> 0.9"},
      # EXLA 0.13.1 builds against fine 0.1, not 0.2.
      {:fine, "~> 0.1.6", override: true, runtime: false}
    ]
  end
end
