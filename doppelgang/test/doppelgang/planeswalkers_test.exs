defmodule Doppelgang.PlaneswalkersTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Damage, State}

  @vraska "Vraska, Golgari Queen"

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp loyalty(s, id), do: Map.get(State.permanent(s, id).counters, :loyalty, 0)

  # Vraska cast from the hand, on the battlefield in `first`'s first main phase.
  defp vraska do
    {s, first, second} = start()
    {card, s} = give(s, first, @vraska)
    s = s |> lands(first, "Swamp", 2) |> lands(first, "Forest", 2) |> main(first)
    s = s |> cast(card) |> resolve()
    [walker] = for o <- s.battlefield, o.card.name == @vraska, do: o.id
    {s, first, second, walker}
  end

  test "a planeswalker enters with its printed loyalty (306.5b)" do
    {s, _first, _second, walker} = vraska()
    assert loyalty(s, walker) == 4
  end

  test "a loyalty ability's cost adds or removes loyalty; one a turn, as a sorcery (606)" do
    {s, _first, _second, walker} = vraska()
    assert {:activate, walker, 0} in options(s)
    s = s |> act!({:activate, walker, 0}) |> resolve()
    s = act!(s, :no)
    assert loyalty(s, walker) == 6
    refute Enum.any?(options(s), &match?({:activate, ^walker, _}, &1))
  end

  test "damage to a planeswalker removes loyalty; at 0 it goes to the graveyard (120.3c, 704.5i)" do
    {s, first, _second, walker} = vraska()
    source = State.permanent(s, walker)
    s = Damage.deal(s, source, {:permanent, walker}, 3, :damage)
    assert loyalty(s, walker) == 1
    assert State.permanent(s, walker).damage == 0
    s = Damage.deal(s, source, {:permanent, walker}, 5, :damage)
    s = act!(s, :pass)
    refute on_battlefield?(s, walker)
    assert @vraska in graveyard(s, first)
  end

  test "minus abilities need the loyalty to pay" do
    {s, _first, second, walker} = vraska()
    {bear, s} = put(s, second, "Grizzly Bears")
    refute {:activate, walker, 2} in options(s)
    s = s |> act!({:activate, walker, 1}) |> act!({:target, {:permanent, bear}}) |> resolve()
    refute on_battlefield?(s, bear)
    assert loyalty(s, walker) == 1
  end

  test "an emblem's \"that player loses the game\" (104.3e)" do
    {s, first, second, walker} = vraska()
    s = State.update_permanent(s, walker, &%{&1 | counters: %{loyalty: 9}})
    s = s |> act!({:activate, walker, 2}) |> resolve()
    {bear, s} = put(s, first, "Grizzly Bears")
    s = s |> to_attacks() |> attack([bear]) |> finish_combat()
    s = pass_until(s, &(&1.result != nil))
    assert s.result.winner == first
    assert s.result.losers == %{second => :effect}
  end

  describe "attacking planeswalkers (506.3)" do
    defp walker_to_attack do
      {s, first, second} = start()
      {walker, s} = put(s, second, @vraska, counters: %{loyalty: 4})
      {bear, s} = put(s, first, "Grizzly Bears")
      {to_attacks(s), first, second, walker, bear}
    end

    test "a creature may attack the player or a planeswalker they control" do
      {s, _first, _second, walker, bear} = walker_to_attack()
      assert {:attack, bear} in options(s)
      assert {:attack, bear, walker} in options(s)
    end

    test "unblocked, it deals its combat damage to the planeswalker, not the player" do
      {s, _first, second, walker, bear} = walker_to_attack()
      s = s |> act!({:attack, bear, walker}) |> act!(:done)
      s = finish_combat(s)
      assert loyalty(s, walker) == 2
      assert life(s, second) == 20
    end

    test "a player's view, and a state sampled from it, keep what each attacks" do
      {s, first, _second, walker, bear} = walker_to_attack()
      s = s |> act!({:attack, bear, walker}) |> act!(:done)
      view = Doppelgang.View.for_player(s, first)
      assert view.attack_targets == %{bear => walker}

      decks =
        Map.new(s.order, fn p ->
          player = State.player(s, p)
          cards = player.library ++ player.hand ++ player.graveyard
          cards = cards ++ Enum.filter(s.battlefield, &(&1.owner == p))
          {p, Enum.map(cards, & &1.card.name)}
        end)

      {sampled, _} = Doppelgang.Determinize.sample(view, decks, :rand.seed_s(:exsss, 1))
      assert sampled.attack_targets == %{bear => walker}
    end

    test "if the planeswalker leaves, an unblocked attacker deals no damage (506.4)" do
      {s, _first, second, walker, bear} = walker_to_attack()
      s = s |> act!({:attack, bear, walker}) |> act!(:done)
      s = State.update_permanent(s, walker, &%{&1 | counters: %{loyalty: 0}})
      s = finish_combat(s)
      refute on_battlefield?(s, walker)
      assert life(s, second) == 20
    end
  end

  test "the legend rule: its controller keeps one, the rest go to the graveyard (704.5j)" do
    {s, first, _second} = start()
    {a, s} = put(s, first, @vraska, counters: %{loyalty: 2})
    {b, s} = put(s, first, @vraska, counters: %{loyalty: 5})
    s = act!(s, :pass)
    assert %{kind: :legend_rule, player: ^first} = decision(s)
    s = act!(s, {:keep, b})
    refute on_battlefield?(s, a)
    assert on_battlefield?(s, b)
    assert @vraska in graveyard(s, first)
  end

  test "the rules agent keeps the legend with the most loyalty" do
    {s, first, _second} = start()
    {_a, s} = put(s, first, @vraska, counters: %{loyalty: 2})
    {b, s} = put(s, first, @vraska, counters: %{loyalty: 5})
    s = act!(s, :pass)
    view = Doppelgang.View.for_player(s, first)
    config = Doppelgang.Agents.Rules.init(first, consider: false)
    assert {{:keep, ^b}, _} = Doppelgang.Agents.Rules.choose(view, decision(s), config)
  end

  describe "the rules agent" do
    defp agent_choice(s, p) do
      view = Doppelgang.View.for_player(s, p)
      config = Doppelgang.Agents.Rules.init(p, consider: false)
      {choice, _} = Doppelgang.Agents.Rules.choose(view, decision(s), config)
      choice
    end

    test "attacks a planeswalker it can finish off" do
      {s, first, second} = start()
      {walker, s} = put(s, second, @vraska, counters: %{loyalty: 2})
      {bear, s} = put(s, first, "Grizzly Bears")
      s = to_attacks(s)
      assert agent_choice(s, first) == {:attack, bear, walker}
    end

    test "uses its planeswalker's plus ability in its main phase" do
      {s, first, _second, walker} = vraska()
      assert agent_choice(s, first) == {:activate, walker, 0}
    end
  end

  describe "targets and recipients" do
    defp with_walker do
      {s, first, second} = start()
      {walker, s} = put(s, second, @vraska, counters: %{loyalty: 4})

      {s |> lands(first, "Mountain", 5) |> lands(first, "Swamp", 1) |> main(first), first, second,
       walker}
    end

    test "any target includes planeswalkers (115.4)" do
      {s, first, _second, walker} = with_walker()
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> cast(bolt, [{:permanent, walker}]) |> resolve()
      assert loyalty(s, walker) == 1
    end

    test "\"that player or that planeswalker's controller\": the planeswalker's controller" do
      {s, first, second, walker} = with_walker()
      {bolt, s} = give(s, second, "Lightning Bolt")
      {shock, s} = give(s, second, "Shock")
      {blightning, s} = give(s, first, "Blightning")
      s = s |> cast(blightning, [{:permanent, walker}]) |> resolve()
      assert loyalty(s, walker) == 1
      assert %{kind: :discard, player: ^second} = decision(s)
      s = s |> act!({:discard, bolt}) |> act!({:discard, shock})
      assert graveyard(s, second) |> Enum.sort() == ["Lightning Bolt", "Shock"]
    end

    test "the player or planeswalker that creature is attacking (506.3)" do
      {s, first, second} = start()
      {walker, s} = put(s, second, @vraska, counters: %{loyalty: 4})
      {_raid, s} = put(s, first, "Raid Bombardment")
      {bear, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, bear, walker}) |> act!(:done) |> resolve()
      assert loyalty(s, walker) == 3
      assert life(s, second) == 20
    end
  end

  describe "empower Jace" do
    defp jace(s, p),
      do: Enum.find(s.battlefield, &(&1.controller == p and &1.card.name == "Jace"))

    test "Sanctum Lurker: creates a Jace token with 1 loyalty" do
      {s, first, _second} = start()
      {lurker, s} = give(s, first, "Sanctum Lurker")
      s = s |> lands(first, "Swamp", 3) |> main(first) |> cast(lurker) |> resolve()
      s = resolve(s)
      assert %{token: true, counters: %{loyalty: 1}} = jace(s, first)
      assert :planeswalker in jace(s, first).card.types and jace(s, first).card.colours == [:U]
    end

    test "Repurposed Enforcer: X loyalty, to the Jace it already has" do
      {s, first, _second} = start()
      {enforcer, s} = put(s, first, "Repurposed Enforcer")
      {_bear, s} = put(s, first, "Grizzly Bears")
      s = s |> to_attacks() |> act!({:attack, enforcer}) |> act!(:done) |> resolve()
      assert %{counters: %{loyalty: 2}} = jace(s, first)
      s = s |> finish_combat() |> pass_until(&(&1.turn == 5 and &1.step == :declare_attackers))
      s = s |> act!({:attack, enforcer}) |> act!(:done) |> resolve()
      assert %{counters: %{loyalty: 4}} = jace(s, first)
      assert Enum.count(s.battlefield, &(&1.card.name == "Jace")) == 1
    end

    test "Sanctum Lurker: its planeswalkers stay at 0 loyalty and have its +2" do
      {s, first, second} = start()
      {_lurker, s} = put(s, first, "Sanctum Lurker")
      {enforcer, s} = put(s, first, "Repurposed Enforcer")
      s = s |> to_attacks() |> act!({:attack, enforcer}) |> act!(:done) |> resolve()
      s = s |> finish_combat() |> pass_until(at(3, :main2))
      %{id: id} = jace(s, first)
      # Surveil 1 and Draw a card are its own; the +2 is Sanctum Lurker's.
      assert {:activate, id, 2} in options(s)
      s = State.update_permanent(s, id, &%{&1 | counters: %{loyalty: 1}})
      s = s |> act!({:activate, id, 0}) |> resolve()
      s = if decision(s).kind == :surveil, do: act!(s, hd(options(s))), else: s
      s = resolve(s)
      s = s |> act!(:pass)
      assert jace(s, first).counters == %{}
      life = life(s, second)
      s = pass_until(s, at(5, :main1))
      s = s |> act!({:activate, id, 2}) |> resolve()
      assert life(s, second) == life - 1
      assert jace(s, first).counters == %{loyalty: 2}
    end
  end

  test "the rules agent keeps an untapped legendary creature over a tapped one" do
    {s, first, _second} = start()
    {_a, s} = put(s, first, "Marvin, Murderous Mimic", tapped: true)
    {b, s} = put(s, first, "Marvin, Murderous Mimic")
    s = act!(s, :pass)
    view = Doppelgang.View.for_player(s, first)
    config = Doppelgang.Agents.Rules.init(first, consider: false)
    assert {{:keep, ^b}, _} = Doppelgang.Agents.Rules.choose(view, decision(s), config)
  end
end
