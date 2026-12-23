defmodule Mix.Tasks.Doppelgang.GeneraliseTest do
  # Mix.shell is global; the task's games run in parallel anyway.
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000

  setup do
    Mix.shell(Mix.Shell.Process)
    out = Path.join(System.tmp_dir!(), "generalise-test-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(out) end)
    on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
    %{out: out}
  end

  defp run(args), do: Mix.Tasks.Doppelgang.Generalise.run(args)

  @tag :slow
  test "measures a cube from a few drafts, saves each draft, and skips saved ones", %{out: out} do
    args =
      ~w(--cube on_a_stick --drafts 2 --pairs 3 --games 2 --table-games 0 --net-games 4 --workers 2 --out) ++
        [out]

    run(args)

    files = out |> Path.join("on_a_stick") |> File.ls!() |> Enum.sort()
    assert files == ["draft-1000001.etf", "draft-1000002.etf"]

    draft =
      out |> Path.join("on_a_stick/draft-1000001.etf") |> File.read!() |> :erlang.binary_to_term()

    assert draft.error == nil
    assert length(draft.decks) == 8
    assert Enum.all?(draft.decks, &(length(&1.cards) == 40))
    assert length(draft.games) == 6
    assert length(draft.net) == 4
    assert draft.table == []
    # Positions are packed as `Doppelgang.Value.pack/1` packs them, from both sides.
    k = length(Doppelgang.Value.names())

    for %{positions: %{x: x, y: y, n: n}} <- draft.games, n > 0 do
      assert byte_size(x) == 4 * k * n
      assert byte_size(y) == 4 * n
    end

    summary = File.read!(Path.join(out, "summary-on_a_stick.txt"))
    assert summary =~ "On a Stick"
    assert summary =~ "deck net"
    assert summary =~ "value refit"
    assert summary =~ "net bot"

    # A second run finds both drafts saved and plays nothing.
    stamp = File.stat!(Path.join(out, "on_a_stick/draft-1000001.etf")).mtime
    flush()
    run(args)
    assert File.stat!(Path.join(out, "on_a_stick/draft-1000001.etf")).mtime == stamp
    refute_received {:mix_shell, :info, ["on_a_stick draft" <> _]}

    run(["--report", Path.join(out, "REPORT.txt"), "--out", out])
    assert File.read!(Path.join(out, "REPORT.txt")) =~ "value net: log loss, all positions"
  end

  test "an unknown cube is refused" do
    assert_raise ArgumentError, ~r/no cube/, fn -> run(~w(--cube nope --drafts 1)) end
  end

  defp flush do
    receive do
      _ -> flush()
    after
      0 -> :ok
    end
  end
end
