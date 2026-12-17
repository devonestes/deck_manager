defmodule Doppelgang.OnAStickRestBTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp found(s), do: for(o <- decision(s).context.found, do: o.card.name) |> Enum.sort()

  describe "searching for a card of a kind (701.19)" do
    test "Starfield Shepherd: a basic Plains or a creature card with mana value 1 or less" do
      library = ["Grizzly Bears", "Llanowar Elves", "Plains", "Island", "Phyrexian Arena"]
      deck = List.duplicate("Island", 7) ++ library ++ List.duplicate("Island", 20)
      {s, first, _second} = start([deck, deck])
      s = lands(s, first, "Plains", 5)
      {shepherd, s} = give(s, first, "Starfield Shepherd")
      s = s |> main(first) |> cast(shepherd) |> resolve()
      assert %{kind: :search} = decision(s)
      assert found(s) == ["Llanowar Elves", "Plains"]
    end

    test "Pia, Aether Ascetic: an enchantment card, after discarding" do
      library = ["Grizzly Bears", "Phyrexian Arena", "Faith's Fetters"]
      deck = List.duplicate("Island", 7) ++ library ++ List.duplicate("Island", 20)
      {s, first, _second} = start([deck, deck])
      s = lands(s, first, "Forest", 3)
      {pia, s} = give(s, first, "Pia, Aether Ascetic")
      s = s |> main(first) |> cast(pia) |> resolve()
      assert %{kind: :may} = decision(s)
      s = act!(s, :yes)
      s = if decision(s).kind == :search, do: s, else: act!(s, hd(options(s)))
      assert %{kind: :search} = decision(s)
      assert found(s) == ["Faith's Fetters", "Phyrexian Arena"]
    end
  end
end
