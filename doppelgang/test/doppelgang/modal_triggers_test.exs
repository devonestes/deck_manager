defmodule Doppelgang.ModalTriggersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp channeler(s, p) do
    {card, s} = give(s, p, "Aether Channeler")
    s = s |> lands(p, "Island", 3) |> main(p)
    s |> act!({:cast, card}) |> pay() |> resolve()
  end

  describe "modal triggered abilities (700.2, 603.3c)" do
    test "the controller chooses a mode as it goes on the stack, then only its targets" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      s = channeler(s, first)

      assert %{kind: :choose_modes, options: [{:modes, [0]}, {:modes, [1]}, {:modes, [2]}]} =
               decision(s)

      s = act!(s, {:modes, [1]})
      assert {:target, {:permanent, bears}} in options(s)
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      refute on_battlefield?(s, bears)
      assert Enum.any?(State.hand(s, second), &(&1.card.name == "Grizzly Bears"))
      refute Enum.any?(s.battlefield, &(&1.card.name == "Bird"))
    end

    test "a mode whose targets can't be chosen isn't offered" do
      {s, first, _} = start()
      s = channeler(s, first)
      assert decision(s).options == [{:modes, [0]}, {:modes, [2]}]
    end

    test "the token mode creates a Bird" do
      {s, first, _} = start()
      s = s |> channeler(first) |> act!({:modes, [0]}) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Bird"))
    end

    test "only the chosen mode's effects happen" do
      {s, first, _} = start()
      s = channeler(s, first)
      hand = length(State.hand(s, first))
      s = s |> act!({:modes, [2]}) |> resolve()
      assert length(State.hand(s, first)) == hand + 1
      refute Enum.any?(s.battlefield, &(&1.card.name == "Bird"))
    end
  end

  describe "Junji, the Midnight Sky" do
    defp junji_dies(s, p) do
      {junji, s} = put(s, p, "Junji, the Midnight Sky")
      s = State.destroy(s, State.permanent(s, junji))
      pass_until(s, &(&1.pending != nil))
    end

    test "puts a non-Dragon creature card from any graveyard onto the battlefield under your control" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")
      {_, s} = State.leave_battlefield(s, State.permanent(s, bears), :graveyard)
      [card] = State.player(s, second).graveyard
      s = junji_dies(s, first)
      assert %{kind: :choose_modes} = decision(s)
      s = act!(s, {:modes, [1]})
      targets = options(s)
      assert {:target, {:card, card.id}} in targets
      # Junji itself is a Dragon.
      assert length(targets) == 1
      s = s |> act!({:target, {:card, card.id}}) |> resolve()

      assert [%{controller: ^first, owner: ^second}] =
               Enum.filter(s.battlefield, &(&1.card.name == "Grizzly Bears"))

      assert life(s, first) == 18
    end

    test "or each opponent discards two cards and loses 2 life" do
      {s, first, second} = start()
      s = junji_dies(s, first)
      hand = length(State.hand(s, second))
      s = s |> act!({:modes, [0]}) |> resolve()
      s = pass_until(s, &(&1.stack == [] and &1.pending == nil))
      assert length(State.hand(s, second)) == hand - 2
      assert life(s, second) == 18
    end
  end
end
