defmodule Doppelgang.NeoAuditA1ArtifactsTest do
  # Colourless cards of Kamigawa: Neon Dynasty in their corners, against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, MadeUp, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp exiled(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp library(s, p), do: State.player(s, p).library
  defp keywords(s, id), do: Characteristics.keywords(s, State.permanent(s, id))

  defp untapped(s, p, type),
    do:
      Enum.count(s.battlefield, &(&1.controller == p and not &1.tapped and type in &1.card.types))

  defp say(answers),
    do: fn %{options: options} -> Enum.find(answers, hd(options), &(&1 in options)) end

  defp respond(s, p, name, targets) do
    {id, s} = give(s, p, name)
    s = s |> rich(p) |> pass_until(&(&1.priority == p)) |> cast(id, targets)
    depth = length(s.stack)
    pass_until(s, &(length(&1.stack) < depth or &1.pending != nil))
  end

  defp pay_ward(s) do
    if decision(s).kind == :pay_unless,
      do: s |> act!(Enum.find(options(s), &(&1 != :decline))) |> pay_ward(),
      else: s
  end

  defp play(s, answers) do
    case decision(s) do
      %{kind: :pay} ->
        pay(s)

      %{options: options} = d ->
        case Enum.find(answers, &(&1 in options)) do
          nil -> if s.pending, do: flunk(inspect(d)), else: s
          answer -> s |> act!(answer) |> play(answers)
        end
    end
  end

  describe "Bronze Cudgels" do
    test "the bonus stays with the creature equipped as it resolved, or last equipped" do
      {s, a, _} = table()
      {[bears, elf], s} = put_all(s, a, ["Grizzly Bears", "Ornithopter"])
      {cudgels, s} = put(s, a, "Bronze Cudgels", attached_to: bears)
      s = rich(s, a)
      s = s |> activate(cudgels, 0) |> resolve()
      moved = s |> activate(cudgels, 1, [perm(elf)]) |> resolve()
      assert size(moved, bears) == {3, 2} and size(moved, elf) == {0, 2}

      gone =
        s
        |> activate(cudgels, 0)
        |> respond(a, "Disenchant", [{:permanent, cudgels}])
        |> resolve()

      assert size(gone, bears) == {5, 2}
    end
  end

  test "Circuit Mender and Papercraft Decoy: leaving any way, for who controlled them last" do
    {s, a, b} = table()
    {mender, s} = put(s, a, "Circuit Mender", owner: b)
    {decoy, s} = put(s, a, "Papercraft Decoy", owner: b, token: true)
    s = rich(s, a)
    n = length(library(s, a))
    s = s |> respond(a, "Unsummon", [{:permanent, mender}]) |> finish()
    assert length(library(s, a)) == n - 1 and "Circuit Mender" in hand(s, b)
    s = s |> respond(a, "Unsummon", [{:permanent, decoy}]) |> finish(say([:yes]))
    assert length(library(s, a)) == n - 2
  end

  test "Dramatist's Puppet: another counter of a kind on an opponent's, itself without any" do
    {s, a, b} = table()
    {theirs, s} = put(s, b, "Patchwork Automaton", counters: %{p1p1: 2, charge: 1})
    {puppet, s} = give(s, a, "Dramatist's Puppet")
    s = s |> rich(a) |> cast(puppet) |> act!(:pass) |> act!(:pass) |> act!(perm(theirs))
    # Its ward.
    s = s |> pass_until(&(&1.pending != nil)) |> pay_ward()
    s = finish(s)
    assert on_battlefield?(s, theirs)
    assert counters(s, theirs, :p1p1) in [1, 3] and counters(s, theirs, :charge) in [0, 2]
  end

  describe "Eater of Virtue" do
    test "protection and hexproof too, from an opponent's card, until the Eater is a new object" do
      {s, a, b} = table()

      card =
        MadeUp.card(
          "Proud One {W}\nCreature — Knight 1/1\nProtection from red\nHexproof, trample, vigilance"
        )

      {knight, s} = MadeUp.into(s, b, :battlefield, card)
      s = State.update_permanent(s, knight, &%{&1 | controller: a})
      {eater, s} = put(s, a, "Eater of Virtue", attached_to: knight)
      {bears, s} = put(s, a, "Grizzly Bears")

      {wrath, s} =
        MadeUp.into(
          s,
          a,
          :hand,
          MadeUp.card(
            "Little End {B}\nSorcery\nEach player sacrifices a creature of their choice."
          )
        )

      s = s |> rich(a) |> cast(wrath) |> finish(say([{:sacrifice, knight}]))
      assert exiled(s, b) == ["Proud One"]
      s = s |> activate(eater, 0, [perm(bears)]) |> resolve()
      for k <- [:hexproof, :trample, :vigilance], do: assert(has?(s, bears, k))

      assert Enum.any?(keywords(s, bears), &match?({:protection, _}, &1)),
             inspect(keywords(s, bears))

      {shock, s} = give(s, b, "Shock")
      s = s |> lands(b, "Mountain", 1) |> pass_until(&(&1.priority == b))
      refute {:cast, shock} in options(s) and perm(bears) in options(act!(s, {:cast, shock}))
    end

    test "both dying at once" do
      {s, a, _} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Eater of Virtue", attached_to: bears)

      {end_all, s} =
        MadeUp.into(
          s,
          a,
          :hand,
          MadeUp.card("End {B}\nSorcery\nDestroy all artifacts and creatures.")
        )

      s = s |> rich(a) |> cast(end_all) |> finish()
      assert exiled(s, a) == ["Grizzly Bears"]
      assert "Eater of Virtue" in graveyard(s, a)
    end
  end

  test "Eiganjo: legendary creatures only lower the generic mana; an attacker gone, no damage" do
    {s, a, b} = start()
    s = pass_until(s, at(2, :main1))

    {[_, _, _], s} =
      put_all(s, a, ["Tatsunari, Toad Rider", "Hidetsugu, Devouring Chaos", "Satoru Umezawa"])

    {_, s} = put(s, a, "Eater of Virtue")
    {serra, s} = put(s, b, "Serra Angel")
    {eiganjo, s} = give(s, a, "Eiganjo, Seat of the Empire")
    s = lands(s, a, "Plains", 1)
    s = pass_until(s, &(&1.step == :declare_attackers)) |> act!({:attack, serra}) |> act!(:done)
    s = pass_until(s, &(&1.priority == a))
    s = s |> act!({:activate_in_hand, eiganjo, 0}) |> act!(perm(serra)) |> pay() |> resolve()
    refute on_battlefield?(s, serra)
    assert "Eiganjo, Seat of the Empire" in graveyard(s, a)
  end

  test "Takenuma: a milled creature or planeswalker comes to hand, not a Vehicle or Takenuma" do
    {s, a, _} = table()
    {_, s} = on_top(s, a, "Brute Suit")
    {_, s} = on_top(s, a, "Liliana of the Veil")
    {_, s} = on_top(s, a, "Grizzly Bears")
    {take, s} = give(s, a, "Takenuma, Abandoned Mire")
    s = s |> rich(a) |> act!({:activate_in_hand, take, 0}) |> pay() |> act!(:pass) |> act!(:pass)
    assert length(options(s)) == 2
    s = finish(s)
    assert Enum.count(hand(s, a), &(&1 in ["Grizzly Bears", "Liliana of the Veil"])) == 1
    assert Enum.sort(graveyard(s, a)) |> length() == 3
  end

  describe "Mechtitan Core" do
    test "a card taken from exile stays away; an opponent's goes back to them; bounced is leaving" do
      {s, a, b} = table()
      {core, s} = put(s, a, "Mechtitan Core")
      {ids, s} = put_all(s, a, ["Ornithopter", "Mobilizer Mech", "Automated Artificer"])
      {theirs, s} = put(s, a, "Brute Suit", owner: b)
      s = s |> rich(a) |> act!({:activate, core, 0})
      s = Enum.reduce([theirs | ids], s, &act!(&2, {:exile, &1})) |> pay() |> resolve()
      [titan] = tokens(s, a)

      s =
        State.update_player(s, a, fn p ->
          %{p | exile: Enum.reject(p.exile, &(&1.card.name == "Ornithopter"))}
        end)

      s = s |> respond(a, "Unsummon", [{:permanent, titan.id}]) |> finish()
      assert [%{tapped: true}] = mine(s, b, "Brute Suit")
      assert length(mine(s, a, "Mobilizer Mech")) == 1
      assert mine(s, a, "Ornithopter") == []
      assert exiled(s, a) == ["Mechtitan Core"]
    end

    test "two tokens from one Core: the first to leave brings the cards back, once" do
      {s, a, _} = table()
      {_, s} = put_all(s, a, ["Doubling Season", "Mirror Box"])
      {core, s} = put(s, a, "Mechtitan Core")

      {ids, s} =
        put_all(s, a, ["Ornithopter", "Mobilizer Mech", "Automated Artificer", "Brute Suit"])

      s = s |> rich(a) |> act!({:activate, core, 0})
      s = Enum.reduce(ids, s, &act!(&2, {:exile, &1})) |> pay() |> resolve()
      assert [one, two] = tokens(s, a)
      s = s |> respond(a, "Unsummon", [{:permanent, one.id}]) |> finish()
      assert length(mine(s, a, "Brute Suit")) == 1
      s = s |> respond(a, "Unsummon", [{:permanent, two.id}]) |> finish()
      assert length(mine(s, a, "Brute Suit")) == 1
      assert exiled(s, a) == ["Mechtitan Core"]
    end
  end

  test "Mirror Box gone, the legend rule is back at once" do
    {s, a, _} = table()
    {box, s} = put(s, a, "Mirror Box")
    {_, s} = put_all(s, a, ["Tatsunari, Toad Rider", "Tatsunari, Toad Rider"])
    s = s |> respond(a, "Disenchant", [{:permanent, box}]) |> finish()
    assert length(mine(s, a, "Tatsunari, Toad Rider")) == 1
  end

  describe "Ninja's Kunai" do
    test "the Kunai deals the damage, not the creature" do
      {s, a, b} = table()
      {link, s} = put(s, a, "Vampire Nighthawk")
      {kunai, s} = put(s, a, "Ninja's Kunai", attached_to: link)
      {elder, s} = put(s, b, "Serra Angel")
      s = rich(s, a)
      [ability] = for({:activate, ^link, _} = o <- options(s), do: o)
      s = s |> act!(ability) |> act!(perm(elder)) |> pay()
      assert State.permanent(s, link).tapped and not on_battlefield?(s, kunai)
      s = resolve(s)
      assert life(s, a) == 20
      assert on_battlefield?(s, elder)
    end

    test "nobody else can sacrifice it for theirs" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, b, "Ninja's Kunai", attached_to: bears)
      s = rich(s, a)
      assert for({:activate, ^bears, _} = o <- options(s), do: o) == []
    end
  end

  test "Simian Sling: the equipped creature deals the damage" do
    {s, a, b} = table()
    {hawk, s} = put(s, a, "Vampire Nighthawk")
    {sling, s} = put(s, a, "Simian Sling")
    {serra, s} = put(s, b, "Serra Angel")
    s = s |> rich(a) |> activate(sling, 0, [perm(hawk)]) |> resolve()
    s = s |> to_attacks() |> attack([hawk]) |> block([{serra, hawk}])
    s = pass_until(s, &(&1.stack == []))
    assert {life(s, a), life(s, b)} == {21, 19}
  end

  describe "Reckoner Bankbuster" do
    test "gone in response, its last counters are what counts" do
      for {left, made} <- [{1, 2}, {2, 0}] do
        {s, a, _} = table()
        {bank, s} = put(s, a, "Reckoner Bankbuster", counters: %{charge: left})

        s =
          s
          |> rich(a)
          |> activate(bank, 0)
          |> respond(a, "Disenchant", [{:permanent, bank}])
          |> resolve()

        assert length(tokens(s, a)) == made, "#{left} left"
      end
    end

    test "enters with three; its Pilot crews 3 alone" do
      {s, a, _} = table()
      {card, s} = give(s, a, "Reckoner Bankbuster")
      s = s |> rich(a) |> cast(card) |> resolve()
      [bank] = mine(s, a, "Reckoner Bankbuster")
      assert counters(s, bank.id, :charge) == 3
      s = State.update_permanent(s, bank.id, &%{&1 | counters: %{charge: 1}})
      s = s |> activate(bank.id, 0) |> resolve()
      [pilot] = for t <- tokens(s, a), t.card.name == "Pilot", do: t.id
      s = act!(s, {:activate, bank.id, 1})
      s = if s.pending, do: s |> act!(hd(options(s))), else: s
      s = if s.pending, do: s |> act!(:done), else: s
      s = resolve(s)
      assert State.permanent(s, pilot).tapped
      assert Characteristics.creature?(s, State.permanent(s, bank.id))
    end
  end

  test "Reito Sentinel: to the bottom of its owner's library" do
    {s, a, b} = table()
    {sentinel, s} = put(s, a, "Reito Sentinel")
    {bears, s} = in_graveyard(s, b, "Grizzly Bears")
    s = s |> rich(a) |> act!({:activate, sentinel, 0})
    pick = Enum.find(options(s), &(inspect(&1) =~ ~r/\b#{bears}\b/))
    s = s |> act!(pick) |> pay() |> resolve()
    assert List.last(library(s, b)).card.name == "Grizzly Bears"
  end

  test "Runaway Trash-Bot counts a card that's both once" do
    {s, a, b} = table()
    {bot, s} = put(s, a, "Runaway Trash-Bot")
    {_, s} = MadeUp.into(s, a, :graveyard, MadeUp.card("Odd Shrine {2}\nArtifact Enchantment"))
    {_, s} = in_graveyard(s, a, "Shock")
    {_, s} = in_graveyard(s, b, "Brute Suit")
    {_, s} = in_graveyard(s, a, "Tribute to Horobi")
    assert size(s, bot) == {2, 4}
  end

  test "Surgehacker Mech counts as it resolves, itself too if it's still there" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Brute Suit")
    {_, s} = put(s, b, "Brute Suit")
    {lili, s} = put(s, b, "Liliana of the Veil", counters: %{loyalty: 6})
    {mech, s} = give(s, a, "Surgehacker Mech")
    s = s |> rich(a) |> cast(mech) |> act!(:pass) |> act!(:pass)
    s = if s.pending, do: act!(s, perm(lili)), else: s
    assert counters(resolve(s), lili, :loyalty) == 2
    [it] = mine(s, a, "Surgehacker Mech")
    t = s |> respond(a, "Disenchant", [{:permanent, it.id}]) |> resolve()
    assert counters(t, lili, :loyalty) == 4
  end

  test "Network Terminal: an artifact creature that just came may be tapped for it" do
    {s, a, _} = table()
    {crab, s} = give(s, a, "Searchlight Companion")
    s = s |> rich(a) |> cast(crab) |> finish()
    {terminal, s} = put(s, a, "Network Terminal")
    [%{id: it}] = mine(s, a, "Searchlight Companion")
    n = untapped(s, a, :artifact)
    s = act!(s, {:activate, terminal, 5}) |> play([{:tap, it}]) |> finish()
    assert State.permanent(s, it).tapped and untapped(s, a, :artifact) == n - 2
  end

  test "Shrine Steward finds an Aura or a Shrine, or nothing" do
    {s, a, _} = table()
    {_, s} = on_top(s, a, "Twisted Embrace")
    {_, s} = on_top(s, a, "Go-Shintai of Hidden Cruelty")
    {_, s} = on_top(s, a, "Oblivion Ring")
    {steward, s} = give(s, a, "Shrine Steward")

    s =
      s
      |> rich(a)
      |> cast(steward)
      |> act!(:pass)
      |> act!(:pass)
      |> pass_until(&(&1.pending != nil))

    assert "Shrine Steward" not in hand(finish(s, say([:no])), a)
    s = act!(s, :yes)
    assert Enum.count(options(s), &is_tuple/1) == 2, inspect(options(s))
    s = finish(s)
    assert Enum.any?(hand(s, a), &(&1 in ["Twisted Embrace", "Go-Shintai of Hidden Cruelty"]))
  end

  test "Mech Hangar's mana: a Pilot or Vehicle spell only; its Vehicle has its own size" do
    {s, a, b} = table()
    {hangar, s} = put(s, a, "Mech Hangar")
    {suit, s} = put(s, b, "Surgehacker Mech")
    {bike, s} = give(s, a, "High-Speed Hoverbike")
    {decoy, s} = give(s, a, "Papercraft Decoy")
    one = lands(s, a, "Island", 1)
    assert {:cast, bike} in options(one) and {:cast, decoy} in options(one)
    s = lands(s, a, "Island", 3)
    index = 6
    s = s |> act!({:activate, hangar, index}) |> act!(perm(suit)) |> pay() |> resolve()
    assert Characteristics.creature?(s, State.permanent(s, suit)) and size(s, suit) == {5, 5}
  end
end
