defmodule DoppelgangWeb.BotsTest do
  use ExUnit.Case, async: false

  alias Doppelgang.{ArchetypeModel, DeckNets, Environment, Value}

  test "the table's play options carry the champion's per-deck nets and route a deck to its net" do
    dir = Path.join(System.tmp_dir!(), "web_decknets_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "params.etf"), :erlang.term_to_binary(block_at: 12))
    Value.save(Value.load(), Path.join(dir, "value.etf"))

    model = ArchetypeModel.load("fdn")
    names = :fdn |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)
    index = DeckNets.sync(dir, dir, model, names, 1)
    base = DeckNets.dir(dir)

    for {_, id} <- index.ids,
        do: DeckNets.put_entry(base, id, %{params: [block_at: 33], value: nil})

    System.put_env("CHAMPION_DIR_FDN", dir)
    on_exit(fn -> System.delete_env("CHAMPION_DIR_FDN") end)

    opts = DoppelgangWeb.Bots.play_opts(:fdn)
    assert %{dir: _} = opts[:deck_nets]

    deck =
      index.table.lift
      |> Enum.sort_by(fn {_name, lift} -> -Enum.at(lift, 1) end)
      |> Enum.take(23)
      |> Enum.map(&elem(&1, 0))

    routed = Doppelgang.PlayModel.apply_to([deck: deck] ++ opts)
    assert routed[:block_at] == 33
  end
end
