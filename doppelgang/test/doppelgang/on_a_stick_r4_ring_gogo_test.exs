defmodule Doppelgang.OnAStickR4RingGogoTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Combat, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "copying an ability (707.10)" do
    test "Gogo reads as copying a target ability of yours X times, never itself, X at least 1" do
      assert [
               %{
                 targets: [{:ability, [{:controller, :you}]}],
                 effects: [{:copy_spell, {:target, 0}, {:amount, :x}}],
                 cost: [{:mana, [:X, :X]}, :tap],
                 uncopyable: true,
                 x_min: 1
               }
             ] = Card.get("Gogo, Master of Mimicry").abilities
    end

    test "Gogo copies Prodigal Sorcerer's ability twice, each copy free to change its target" do
      {s, first, second} = start()
      s = main(s, first)
      s = lands(s, first, "Island", 4)
      {sorcerer, s} = put(s, first, "Prodigal Sorcerer")
      {gogo, s} = put(s, first, "Gogo, Master of Mimicry")
      {bears, s} = put(s, second, "Grizzly Bears")

      s = s |> act!({:activate, sorcerer, 0}) |> act!({:target, {:player, second}})
      [ping] = s.stack
      s = act!(s, {:activate, gogo, 0})
      # X can't be 0; with four Islands, X is 1 or 2.
      assert %{kind: :choose_x, options: options} = decision(s)
      assert Enum.sort(options) == [{:x, 1}, {:x, 2}]
      s = s |> act!({:x, 2}) |> act!({:target, {:spell, ping.id}}) |> pay()
      s = s |> act!(:pass) |> act!(:pass)

      # The first copy: keep the player; the second: the Bears.
      assert %{kind: :target, options: [{:target, {:player, ^second}} | _]} = decision(s)
      s = act!(s, {:target, {:player, second}})
      assert %{kind: :target} = decision(s)
      s = act!(s, {:target, {:permanent, bears}})
      assert [%{copy: true}, %{copy: true}, %{id: id}] = s.stack
      assert id == ping.id

      s = resolve(s)
      assert life(s, second) == 18
      assert State.permanent(s, bears).damage == 1
    end
  end

  # The Ring tempts `p`, from an ability on the stack, `bearer` chosen as their Ring-bearer.
  defp tempt(s, p, bearer) do
    ability = %Object{
      id: s.next_id,
      card: %Card{name: "Test"},
      owner: p,
      controller: p,
      ability: %{source: nil, effects: [{:tempt}], targets: [], costs: []}
    }

    s = %{s | stack: [ability | s.stack], next_id: s.next_id + 1, priority: p}
    s = s |> act!(:pass) |> act!(:pass)
    assert %{kind: :ring_bearer, options: options} = decision(s)
    assert {:ring_bearer, bearer} in options
    act!(s, {:ring_bearer, bearer})
  end

  describe "the Ring tempts you (701.54)" do
    test "Sauron reads its lines: amass, the Ring tempting, its own trigger and its ward" do
      card = Card.get("Sauron, the Dark Lord")

      assert [
               %{effects: [{:amass, :orc, 1, "Orc Army"}]},
               %{
                 when: {:deals_damage, {:permanent, [{:subtype, :army}, {:controller, :you}]}, _},
                 effects: [{:tempt}]
               },
               %{when: {:tempted, :you, %{}}, effects: [{:may, :you, _, [{:draw, 4, :you}], []}]}
             ] = card.triggers

      assert {:action, [{:sacrifice_one, {:any_of, [_, _]}}]} = card.ward
    end

    test "an Army's combat damage tempts Sauron's controller, who chooses a Ring-bearer" do
      {s, first, second} = start()
      {sauron, s} = put(s, first, "Sauron, the Dark Lord")
      army = %Object{id: s.next_id, card: Card.token("Orc Army"), owner: first, controller: first}
      army = %{army | counters: %{p1p1: 2}}
      s = %{State.put_battlefield(s, s.battlefield ++ [army]) | next_id: s.next_id + 1}

      s = s |> to_attacks() |> attack([army.id])
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :ring_bearer))
      assert life(s, second) == 18
      s = act!(s, {:ring_bearer, sauron})
      assert %{ring: 1, ring_bearer: ^sauron} = State.player(s, first)
      assert :legendary in Characteristics.supertypes(s, State.permanent(s, sauron))

      # "Whenever the Ring tempts you, you may discard your hand. If you do, draw four."
      s = pass_until(s, &(&1.pending != nil and decision(&1).kind == :may))
      hand = length(State.player(s, first).hand)
      s = s |> act!(:yes) |> resolve()
      assert length(State.player(s, first).hand) == 4
      assert length(State.player(s, first).graveyard) >= hand
    end

    test "the emblem gains its abilities in order, at most four" do
      {s, first, _second} = start()
      s = main(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = Enum.reduce(1..5, s, fn _, s -> tempt(s, first, bears) end)
      assert State.player(s, first).ring == 4
      ring = for %{delayed: t, until: :game, player: ^first} <- s.effects, do: t.when
      assert length(ring) == 3
    end

    test "a Ring-bearer with all four: blocked only by power no greater, loots, sacrifices its blocker, drains" do
      {s, first, second} = start()
      s = main(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = Enum.reduce(1..4, s, fn _, s -> tempt(s, first, bears) end)
      {giant, s} = put(s, second, "Silver Drake")
      {wall, s} = put(s, second, "Treetop Snarespinner")

      refute Combat.can_block?(s, State.permanent(s, giant), State.permanent(s, bears))
      assert Combat.can_block?(s, State.permanent(s, wall), State.permanent(s, bears))

      s = to_attacks(s)
      s = Enum.reduce([bears], s, &act!(&2, {:attack, &1})) |> act!(:done)
      # Whenever your Ring-bearer attacks: draw, then discard.
      s = pass_until(s, &(&1.pending != nil or &1.step != :declare_attackers))
      s = if decision(s).kind == :discard, do: act!(s, hd(options(s))), else: s
      s = pass_until(s, &(&1.pending != nil or &1.step not in [:declare_attackers]))
      s = block(s, [{wall, bears}])
      s = finish_combat(s)
      s = pass_until(s, &(&1.step == :main2))
      refute on_battlefield?(s, wall)
      assert "Treetop Snarespinner" in graveyard(s, second)
    end

    test "unblocked, the Ring-bearer's combat damage makes each opponent lose 3 life" do
      {s, first, second} = start()
      s = main(s, first)
      {bears, s} = put(s, first, "Grizzly Bears")
      s = Enum.reduce(1..4, s, fn _, s -> tempt(s, first, bears) end)
      s = s |> to_attacks() |> attack([bears])
      s = if decision(s).kind == :discard, do: act!(s, hd(options(s))), else: s
      s = s |> finish_combat() |> pass_until(&(&1.step == :main2))
      assert life(s, second) == 20 - 2 - 3
    end
  end
end
