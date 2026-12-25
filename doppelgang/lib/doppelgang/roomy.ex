defmodule Doppelgang.Roomy do
  @moduledoc """
  The decks' networks are shared by all processes as persistent terms, and Erlang keeps those in an area whose size is
  fixed when it starts: 1 GB, which the networks of a few environments fill, and then the VM ends at once. Tasks that load
  many start again with 8 GB (only reserved, not used) if they weren't started so: `ELIXIR_ERL_OPTIONS="+MIscs 8192"`.
  """

  @options "+MIscs 8192"

  def options, do: @options

  @doc "Whether this VM has the bigger area."
  def roomy?, do: String.contains?(System.get_env("ELIXIR_ERL_OPTIONS") || "", "+MIscs")

  @doc "Runs `fun` if there is room; else `mix` with `args` in a VM that has it, ending with its status."
  def run(args, fun) do
    if roomy?() do
      fun.()
    else
      options = String.trim("#{System.get_env("ELIXIR_ERL_OPTIONS")} #{@options}")

      {_, status} =
        System.cmd("mix", args,
          env: [{"ELIXIR_ERL_OPTIONS", options}],
          into: IO.stream(),
          stderr_to_stdout: true
        )

      if status != 0, do: exit({:shutdown, status})
      :ok
    end
  end
end
