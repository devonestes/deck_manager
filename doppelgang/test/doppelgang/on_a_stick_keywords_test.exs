defmodule Doppelgang.OnAStickKeywordsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))

  describe "pitch evoke (702.74a): Evoke—Exile a white card from your hand" do
    test "Solitude cast for free by exiling another white card, then sacrificed" do
      {s, first, second} = start()
      {solitude, s} = give(s, first, "Solitude")
      {other, s} = give(s, first, "Solitude")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      assert {:cast_with, solitude, :evoke} in options(s)
      s = act!(s, {:cast_with, solitude, :evoke})
      # The card being cast can't pay for itself.
      assert %{kind: :exile_cost, options: [{:exile, ^other}]} = decision(s)
      s = act!(s, {:exile, other})
      assert [%{card: %{name: "Solitude"}}] = State.player(s, first).exile
      s = resolve(s)
      s = settle(s, bears)
      refute on_battlefield?(s, bears)
      refute named(s, "Solitude")
      assert life(s, second) == 22
    end

    test "no other card of the colour, no evoke" do
      {s, first, _} = start()
      {solitude, s} = give(s, first, "Solitude")
      {_bears, s} = give(s, first, "Grizzly Bears")
      s = main(s, first)
      refute {:cast_with, solitude, :evoke} in options(s)
    end
  end

  describe "mana of a colour spent to cast it (601.2h)" do
    test "Catharsis: only the abilities whose colour was spent trigger" do
      {s, first, _} = start()
      s = lands(s, first, "Plains", 6)
      {catharsis, s} = give(s, first, "Catharsis")
      s = s |> main(first) |> cast(catharsis) |> resolve()
      assert named(s, "Catharsis").spent == %{W: 6}
      s = resolve(s)
      assert length(Enum.filter(s.battlefield, &(&1.card.name == "Kithkin"))) == 2
      assert s.stack == []
    end

    test "the condition reads as a count of one colour" do
      assert %{triggers: [%{condition: {:mana_spent_of, :R, 2}}, _]} = Card.get("Vibrance")
    end
  end

  describe "the Incarnations' enters abilities" do
    test "Grief: its controller chooses a nonland card, creature or not" do
      {s, first, second} = start()
      s = lands(s, first, "Swamp", 4)
      {grief, s} = give(s, first, "Grief")
      s = State.update_player(s, second, &%{&1 | hand: []})
      {bears, s} = give(s, second, "Grizzly Bears")
      {_land, s} = give(s, second, "Forest")
      s = s |> main(first) |> cast(grief) |> resolve()
      s = if decision(s).kind == :target, do: act!(s, hd(options(s))), else: s
      s = resolve(s)
      assert %{kind: :choose_from_hand, options: [{:choose, ^bears}]} = decision(s)
      s = act!(s, {:choose, bears})
      assert "Grizzly Bears" in graveyard(s, second)
    end

    test "Endurance: up to one target player's graveyard to the bottom of their library" do
      {s, first, second} = start()
      s = lands(s, first, "Forest", 3)
      {endurance, s} = give(s, first, "Endurance")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = State.update_player(s, second, &%{&1 | graveyard: []})
      {_, s} = Doppelgang.State.leave_battlefield(s, State.permanent(s, bears), :graveyard)
      library = length(State.player(s, second).library)
      s = s |> main(first) |> cast(endurance) |> resolve()
      assert %{kind: :target, options: options} = decision(s)
      assert :no_target in options
      s = s |> act!({:target, {:player, second}}) |> resolve()
      assert State.player(s, second).graveyard == []
      assert length(State.player(s, second).library) == library + 1
      assert List.last(State.player(s, second).library).card.name == "Grizzly Bears"
    end

    test "Subtlety puts a creature spell on top of its owner's library" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 4)
      s = lands(s, second, "Forest", 2)
      s = State.update_player(s, first, &%{&1 | hand: []})
      {subtlety, s} = give(s, first, "Subtlety")
      {bears, s} = give(s, second, "Grizzly Bears")
      s = s |> pass_until(at(2, :main1)) |> cast(bears)
      assert decision(s).player == second
      s = act!(s, :pass)
      s = s |> act!({:cast, subtlety}) |> pay() |> act!(:pass) |> act!(:pass)
      # The trigger targets the creature spell still on the stack.
      assert %{kind: :target, options: [{:target, {:spell, _}} = spell, :no_target]} = decision(s)
      s = act!(s, spell)
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :top_or_bottom, player: ^second} = decision(s)
      s = act!(s, :top)
      assert [%{card: %{name: "Grizzly Bears"}} | _] = State.player(s, second).library
      refute Enum.any?(s.stack, &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "protection from a creature type (702.16a)" do
    test "Yawgmoth: Humans can't block it or damage it; others can" do
      {s, first, second} = start()
      {yawgmoth, s} = put(s, first, "Yawgmoth, Thran Physician")
      {paladin, s} = put(s, second, "Accorder Paladin")
      {bears, s} = put(s, second, "Grizzly Bears")
      me = State.permanent(s, yawgmoth)
      assert me.card.keywords == [{:protection, {:subtype, :human}}]
      refute Doppelgang.Combat.can_block?(s, State.permanent(s, paladin), me)
      assert Doppelgang.Combat.can_block?(s, State.permanent(s, bears), me)

      s =
        Doppelgang.Damage.deal(s, State.permanent(s, paladin), {:permanent, yawgmoth}, 2, :damage)

      assert State.permanent(s, yawgmoth).damage == 0
    end
  end

  describe "fabricate (702.123a)" do
    for {answer, counters, servos} <- [{:yes, %{p1p1: 2}, 0}, {:no, %{}, 2}] do
      test "Angel of Invention: #{answer} to the counters" do
        {s, first, _} = start()
        s = lands(s, first, "Plains", 5)
        {angel, s} = give(s, first, "Angel of Invention")
        s = s |> main(first) |> cast(angel) |> resolve()
        assert %{kind: :may} = decision(s)
        s = act!(s, unquote(answer))
        assert named(s, "Angel of Invention").counters == unquote(Macro.escape(counters))
        assert length(Enum.filter(s.battlefield, &(&1.card.name == "Servo"))) == unquote(servos)
      end
    end
  end

  describe "reinforce (702.77a)" do
    test "Wren's Run Hydra: discarded for {X}{G}{G}, X +1/+1 counters on target creature" do
      {s, first, _} = start()
      s = lands(s, first, "Forest", 4)
      {hydra, s} = give(s, first, "Wren's Run Hydra")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = main(s, first)
      assert {:activate_in_hand, hydra, 0} in options(s)
      s = act!(s, {:activate_in_hand, hydra, 0})

      s =
        Enum.reduce_while(1..10, s, fn _, s ->
          case decision(s) do
            %{kind: :choose_x, options: options} ->
              {:cont, act!(s, Enum.max_by(options, &elem(&1, 1)))}

            %{kind: :target} ->
              {:cont, act!(s, {:target, {:permanent, bears}})}

            %{kind: :pay} ->
              {:cont, pay(s)}

            _ ->
              {:halt, s}
          end
        end)

      s = resolve(s)
      assert State.permanent(s, bears).counters == %{p1p1: 2}
      assert "Wren's Run Hydra" in graveyard(s, first)
    end
  end

  # Orders triggers, chooses `target` for any target asked and resolves, until the stack
  # is empty.
  defp settle(s, target) do
    case decision(s) do
      _ when s.stack == [] and s.pending == nil ->
        s

      %{kind: :order_triggers, options: [first | _]} ->
        settle(act!(s, first), target)

      %{options: options} ->
        choice = Enum.find(options, &match?({:target, {_, ^target}}, &1))
        if choice, do: settle(act!(s, choice), target), else: settle(resolve(s), target)
    end
  end
end
