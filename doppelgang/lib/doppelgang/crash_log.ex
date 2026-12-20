defmodule Doppelgang.CrashLog do
  @moduledoc """
  Crashes, memory overruns (`:memory`, counted as crashes) and timeouts of games run by the trophy test bed and the play loop, each saved with
  what reproduces it: the kind, the exception and stacktrace, both decklists, the seed, the
  agent options of both seats (value networks and students included), and the time.

  Files go to the directory in `Application.get_env(:doppelgang, :crash_dir)` (nothing is
  written when it is unset), one ETF file each. `Doppelgang.Trophy.play/6` replays a saved
  case: `case = CrashLog.load(path); Trophy.play(case.deck_a, case.opts_a, case.deck_b,
  case.opts_b, case.seed, case.first)`.
  """

  @doc "Saves one case; returns the path, or nil without a crash directory."
  def record(kind, exception, stacktrace, context) do
    case Application.get_env(:doppelgang, :crash_dir) do
      nil ->
        nil

      dir ->
        File.mkdir_p!(dir)
        stamp = System.unique_integer([:positive, :monotonic])
        name = "#{kind}-#{System.os_time(:second)}-#{stamp}.etf"
        path = Path.join(dir, name)

        case_ =
          Map.merge(context, %{
            kind: kind,
            exception: exception && Exception.format(:error, exception, stacktrace),
            recorded_at: DateTime.utc_now()
          })

        File.write!(path, :erlang.term_to_binary(case_, [:compressed]))
        path
    end
  end

  @doc "A saved case."
  def load(path), do: path |> File.read!() |> :erlang.binary_to_term()

  @doc "How many cases are saved, as `%{crash: n, timeout: m}`."
  def counts do
    case Application.get_env(:doppelgang, :crash_dir) do
      nil ->
        %{crash: 0, timeout: 0}

      dir ->
        files = if File.dir?(dir), do: File.ls!(dir), else: []

        %{
          crash:
            Enum.count(
              files,
              &(String.starts_with?(&1, "crash") or String.starts_with?(&1, "memory"))
            ),
          timeout: Enum.count(files, &String.starts_with?(&1, "timeout"))
        }
    end
  end
end
