defmodule Doppelgang.OnAStickMeldMutateTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, State}

  @gisela "Gisela, the Broken Blade"
  @bruna "Bruna, the Fading Light"
  @brisela "Brisela, Voice of Nightmares"

  defp names(s), do: for(o <- s.battlefield, do: o.card.name)

  # To the first player's end step, with its triggered abilities resolved.
  defp end_step(s), do: s |> pass_until(at(1, :end)) |> resolve()

  describe "meld (701.42, 712.4)" do
    test "Gisela and Bruna meld into Brisela at the end step" do
      {s, first, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, first, @bruna)
      s = end_step(s)

      assert [brisela] = for(o <- s.battlefield, o.card.name == @brisela, do: o)
      refute @gisela in names(s) or @bruna in names(s)
      assert Enum.map(brisela.merged, & &1.card.name) == [@gisela, @bruna]
      assert Characteristics.power_toughness(s, brisela) == {9, 10}
      # 202.3c: the total of its fronts' mana values.
      assert Card.mana_value(brisela.card) == 11
      assert State.player(s, first).exile == []
    end

    test "both cards go to the graveyard when it dies (712.4c)" do
      {s, first, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, first, @bruna)
      s = end_step(s)
      brisela = Enum.find(s.battlefield, &(&1.card.name == @brisela))
      {_, s} = State.leave_battlefield(s, brisela, :graveyard)
      assert Enum.sort(graveyard(s, first)) == [@bruna, @gisela]
      assert Enum.all?(State.player(s, first).graveyard, &(&1.merged == nil))
    end

    test "it returns to its owner's hand as two cards" do
      {s, first, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, first, @bruna)
      s = end_step(s)
      brisela = Enum.find(s.battlefield, &(&1.card.name == @brisela))
      {_, s} = State.leave_battlefield(s, brisela, :hand)
      hand = for o <- State.hand(s, first), do: o.card.name
      assert @gisela in hand and @bruna in hand
    end

    test "nothing melds without Bruna, or with an opponent's Bruna" do
      {s, first, second} = start()
      {_, s} = put(s, first, @gisela)
      s = end_step(s)
      assert @gisela in names(s)

      {s, _, _} = start()
      {_, s} = put(s, first, @gisela)
      {_, s} = put(s, second, @bruna)
      s = end_step(s)
      assert @gisela in names(s) and @bruna in names(s)
      refute @brisela in names(s)
    end

    test "Brisela's opponents can't cast spells with mana value 3 or less" do
      {s, first, second} = start([List.duplicate("Mountain", 60), List.duplicate("Plains", 60)])
      {_, s} = put(s, second, @gisela)
      {_, s} = put(s, second, @bruna)
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 4) |> pass_until(at(1, :main1))
      assert {:cast, bolt} in options(s)

      gisela = Enum.find(s.battlefield, &(&1.card.name == @gisela))
      bruna = Enum.find(s.battlefield, &(&1.card.name == @bruna))
      {g, s} = State.leave_battlefield(s, gisela, :exile)
      {b, s} = State.leave_battlefield(s, bruna, :exile)
      {_, s} = State.meld(s, second, [g.id, b.id], Card.get(@brisela), second)
      refute {:cast, bolt} in options(s)
    end
  end
end
