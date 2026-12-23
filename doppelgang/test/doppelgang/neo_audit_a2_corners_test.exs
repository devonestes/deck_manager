defmodule Doppelgang.NeoAuditA2CornersTest do
  # Kamigawa: Neon Dynasty: cards together, tokens and other players' cards, and what happens
  # when something leaves first.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp the(s, p, name), do: hd(mine(s, p, name)).id
  defp until(s, step), do: pass_until(s, &(&1.step == step and &1.turn == s.turn))
  defp creature?(s, id), do: :creature in Characteristics.types(s, State.permanent(s, id))

  defp settle(s) do
    if s.pending != nil or s.stack == [], do: s, else: s |> act!(:pass) |> settle()
  end

  defp hit(s, p, name, id) do
    {card, s} = give(s, p, name)
    s = if s.priority == p, do: s, else: act!(s, :pass)
    cast(s, card, [{:permanent, id}])
  end

  defp third_chapter(name, attrs) do
    {s, a, b} = table()
    {saga, s} = put(s, a, name, [counters: %{lore: 2}] ++ attrs.(b))
    s = pass_until(s, &(&1.turn == 3 and (&1.stack != [] or &1.pending != nil))) |> settle()
    {s, a, b, saga}
  end

  describe "a Saga's last chapter" do
    test "a token stays in exile, which is nowhere" do
      {s, a, _, saga} = third_chapter("Tales of Master Seshiro", fn _ -> [token: true] end)
      refute on_battlefield?(s, saga)
      assert mine(s, a, "Seshiro's Living Legacy") == []
    end

    test "another player's card comes back under your control" do
      {s, a, b, _} = third_chapter("Tales of Master Seshiro", fn b -> [owner: b] end)
      [legacy] = mine(s, a, "Seshiro's Living Legacy")
      assert legacy.owner == b
      s = s |> rich(a) |> hit(a, "Murder", legacy.id) |> settle()
      assert "Tales of Master Seshiro" in graveyard(s, b)
    end
  end

  test "Kodama: a modified creature that dies dealing trample damage still fetches a land" do
    {s, a, b} = table()
    {_, s} = put(s, a, "Kodama of the West Tree")
    {bears, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Akki War Paint", attached_to: bears)
    {elf, s} = put(s, b, "Llanowar Elves")
    s = s |> to_attacks() |> attack([bears]) |> block([{elf, bears}])
    s = State.add_effect(s, elf, %{power: 5, toughness: 0, until: :end_of_turn})

    most = fn options ->
      Enum.max_by(options, fn
        {:assign, l} -> l |> Enum.map(&inspect/1) |> Enum.find(&(&1 =~ "player")) || ""
        _ -> ""
      end)
    end

    s = pass_until(s, &(decision(&1).kind == :assign_damage))
    s = s |> act!(most.(options(s))) |> finish()
    refute on_battlefield?(s, bears)
    assert life(s, b) < 20
    assert length(mine(s, a, "Plains")) == 1
  end

  describe "Akki Ember-Keeper" do
    test "an equipped creature was modified as it died, whoever's Equipment" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Akki Ember-Keeper")
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, b, "Bonesplitter", attached_to: bears)
      s = s |> rich(a) |> hit(a, "Murder", bears) |> settle()
      assert length(tokens(s, a)) == 1
    end

    test "an attached reconfigure Equipment isn't a creature; a creature dying to the Boar is" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Akki Ember-Keeper")
      {bears, s} = put(s, a, "Grizzly Bears")
      {boar, s} = put(s, a, "Bronzeplate Boar", counters: %{p1p1: 1})
      s = s |> rich(a, 6) |> activate(boar, 0, [perm(bears)]) |> settle()
      s = s |> hit(a, "Disenchant", boar) |> settle()
      refute on_battlefield?(s, boar)
      assert tokens(s, a) == []
    end
  end

  test "an Aura for artifacts stays on the Boar as it's attached, one for creatures doesn't" do
    {s, a, _} = table()
    {boar, s} = put(s, a, "Bronzeplate Boar")
    {bears, s} = put(s, a, "Grizzly Bears")
    {paint, s} = put(s, a, "Akki War Paint", attached_to: boar)
    {pacifism, s} = put(s, a, "Rancor", attached_to: boar)
    s = s |> lands(a, "Mountain", 5) |> activate(boar, 0, [perm(bears)]) |> settle()
    assert on_battlefield?(s, paint) and State.permanent(s, paint).attached_to == boar
    refute on_battlefield?(s, pacifism)
    assert size(s, bears) == {5, 4}
  end

  describe "Weaver of Harmony" do
    test "copies a channel ability of an enchantment card" do
      {s, a, _} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {card, s} = give(s, a, "Careful Cultivation")
      s = s |> rich(a) |> act!({:activate_in_hand, card, 0}) |> pay()
      s = s |> activate(weaver, 0, [{:target, {:spell, hd(s.stack).id}}]) |> settle()
      assert length(tokens(s, a)) == 2
    end

    test "copies channel for X with its X, and new targets" do
      {s, a, _} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {one, s} = put(s, a, "Island")
      {two, s} = put(s, a, "Island")
      {card, s} = give(s, a, "Roaring Earth")
      s = s |> lands(a, "Forest", 7) |> act!({:activate_in_hand, card, 0}) |> act!({:x, 3})
      s = s |> act!(perm(one)) |> pay()
      s = s |> activate(weaver, 0, [{:target, {:spell, hd(s.stack).id}}])
      s = s |> act!(:pass) |> act!(:pass) |> act!(perm(two)) |> settle()
      assert size(s, one) == {3, 3} and size(s, two) == {3, 3}
    end

    test "copies the ability of an enchantment creature that has died, and a reflexive one" do
      {s, a, _} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {shrine, s} = put(s, a, "Go-Shintai of Boundless Vigor")
      s = s |> lands(a, "Forest", 2) |> until(:end) |> settle()
      s = s |> act!(:yes) |> pay() |> act!(perm(shrine))
      s = s |> activate(weaver, 0, [{:target, {:spell, hd(s.stack).id}}])
      s = finish(s, &hd(&1.options))
      assert counters(s, shrine, :p1p1) == 2
    end

    test "of an enchantment creature that left the battlefield" do
      {s, a, _} = table()
      {weaver, s} = put(s, a, "Weaver of Harmony")
      {_, s} = put(s, a, "Akki Ember-Keeper")
      {keeper, s} = put(s, a, "Akki Ember-Keeper", counters: %{p1p1: 1})
      s = s |> rich(a) |> hit(a, "Murder", keeper) |> act!(:pass) |> act!(:pass)
      s = if s.pending, do: act!(s, hd(options(s))), else: s
      # Both saw it die, the dead one too.
      assert length(s.stack) == 2
      s = act!(s, {:activate, weaver, 0})
      assert length(targets(s)) == 2
      s = s |> act!(hd(options(s))) |> pay() |> settle()
      assert length(tokens(s, a)) == 3
    end
  end

  test "Atsushi dying on the opponent's turn: until the end of your next one" do
    {s, a, _} = table()
    {atsushi, s} = put(s, a, "Atsushi, the Blazing Sky")
    s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == a))
    s = s |> rich(a) |> hit(a, "Murder", atsushi) |> settle() |> act!({:modes, [0]}) |> settle()
    ids = for o <- State.player(s, a).exile, do: o.id
    assert length(ids) == 2

    can? = fn s ->
      Enum.any?(options(s), &match?({:play_land, id} when id in [hd(ids), hd(tl(ids))], &1)) or
        Enum.any?(options(s), fn o ->
          is_tuple(o) and Enum.any?(ids, &(&1 in Tuple.to_list(o)))
        end)
    end

    assert can?.(pass_until(s, at(3, :main2)))
    refute can?.(pass_until(s, at(5, :main1)))
  end

  test "Emergence: the land goes to somebody else, so the Aura can't stay on it" do
    {s, a, b} = table()
    {land, s} = put(s, a, "Mountain")
    {aura, s} = put(s, a, "Crackling Emergence", attached_to: land)
    s = State.update_permanent(s, land, &%{&1 | controller: b})
    s = s |> act!(:pass)
    refute on_battlefield?(s, aura)
    assert on_battlefield?(s, land) and not creature?(s, land)
  end

  test "Emergence: damage marked and deathtouch, the land stays with no Aura" do
    {s, a, b} = table()
    {land, s} = put(s, a, "Mountain")
    {aura, s} = put(s, a, "Crackling Emergence", attached_to: land)
    {fang, s} = put(s, b, "Fang of Shigeki")
    s = s |> to_attacks() |> attack([land]) |> block([{fang, land}]) |> finish_combat()
    refute on_battlefield?(s, aura) or on_battlefield?(s, fang)
    assert on_battlefield?(s, land) and has?(s, land, :indestructible)
  end

  test "Kappa Tech-Wrecker through ninjutsu has its counter as it hits" do
    {s, a, b} = table()
    {elf, s} = put(s, a, "Fang of Shigeki")
    {ring, s} = put(s, b, "Oblivion Ring")
    s = s |> lands(a, "Forest", 2) |> to_attacks()
    {kappa, s} = give(s, a, "Kappa Tech-Wrecker")
    s = attack(s, [elf])
    s = pass_until(s, &(&1.step == :declare_blockers and &1.priority == a))
    s = s |> act!({:activate_in_hand, kappa, 0}) |> act!({:return, elf}) |> pay() |> settle()
    kappa = the(s, a, "Kappa Tech-Wrecker")
    assert counters(s, kappa, :deathtouch) == 1
    s = pass_until(s, &(&1.pending != nil)) |> act!(:yes) |> act!(perm(ring)) |> settle()
    refute on_battlefield?(s, ring)
    assert life(s, b) == 19
  end

  test "Kappa Tech-Wrecker gone before the ability resolves: no counter to remove" do
    {s, a, b} = table()
    {kappa, s} = put(s, a, "Kappa Tech-Wrecker", counters: %{deathtouch: 1})
    {ring, s} = put(s, b, "Oblivion Ring")
    s = s |> lands(b, "Swamp", 3) |> to_attacks() |> attack([kappa])
    s = s |> pass_until(&(&1.stack != [] or &1.pending != nil))
    s = s |> act!(:pass) |> hit(b, "Murder", kappa) |> settle()
    assert s.pending == nil and on_battlefield?(s, ring)
  end

  test "March of Burgeoning Life: the target gone, no search; a token's name works too" do
    {s, a, _} = table()
    {bears, s} = put(s, a, "Grizzly Bears", token: true)
    {_, s} = on_top(s, a, "Grizzly Bears")
    {march, s} = give(s, a, "March of Burgeoning Life")
    s = rich(s, a)
    s = finish_choices(act!(s, {:cast, march}), 3, bears)
    gone = s |> hit(a, "Murder", bears) |> settle()
    assert mine(gone, a, "Grizzly Bears") == []
    s = s |> settle() |> finish()
    assert [_, %{tapped: true}] = mine(s, a, "Grizzly Bears")
  end

  defp finish_choices(s, x, target) do
    d = decision(s)

    cond do
      d.kind == :pay or d.kind == :priority -> pay(s)
      perm(target) in d.options -> s |> act!(perm(target)) |> finish_choices(x, target)
      {:x, x} in d.options -> s |> act!({:x, x}) |> finish_choices(x, target)
      {:additional, 0} in d.options -> s |> act!({:additional, 0}) |> finish_choices(x, target)
    end
  end

  test "Grafted Growth on an opponent's land makes mana for them" do
    {s, a, b} = table()
    {land, s} = put(s, b, "Swamp")
    {_, s} = put(s, a, "Grizzly Bears")
    {aura, s} = give(s, a, "Grafted Growth")
    s = s |> rich(a) |> cast(aura, [{:permanent, land}]) |> settle()
    s = s |> act!(hd(options(s))) |> settle()
    refute {:activate, land, 1} in options(s)
    s = pass_until(s, at(2, :main1))
    assert {:activate, land, 1} in options(s)
  end

  test "Storyweave on a Saga whose creature enters this turn; a second finds the Saga gone" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Tales of Master Seshiro", counters: %{lore: 1})
    {one, s} = give(s, a, "Storyweave")
    {two, s} = give(s, a, "Storyweave")
    saga = the(s, a, "Tales of Master Seshiro")
    s = s |> rich(a) |> act!({:cast, two}) |> act!({:modes, [1]}) |> act!(perm(saga)) |> pay()
    s = s |> act!({:cast, one}) |> act!({:modes, [1]}) |> act!(perm(saga)) |> pay()
    # The first resolved makes it 3 lore counters: chapters II and III are done before the second.
    s = finish(s)
    [legacy] = mine(s, a, "Seshiro's Living Legacy")
    assert size(s, legacy.id) == {7, 7}
  end

  test "Shigeki returned to its owner's hand by a player who took it" do
    {s, a, b} = table()
    {shigeki, s} = put(s, a, "Shigeki, Jukai Visionary", owner: b)
    s = s |> lands(a, "Forest", 2) |> activate(shigeki, 0)
    assert "Shigeki, Jukai Visionary" in hand(s, b)
    refute "Shigeki, Jukai Visionary" in hand(s, a)
    s = finish(s)
    assert length(graveyard(s, a)) + length(mine(s, a, "Plains")) == 4
  end

  test "Invoke the Ancients with a doubler of tokens; Walking Skyscraper counts its Spirits" do
    {s, a, _} = table()
    {invoke, s} = give(s, a, "Invoke the Ancients")
    {sky, s} = give(s, a, "Walking Skyscraper")
    s = s |> lands(a, "Forest", 5) |> cast(invoke) |> finish()
    assert [_, _] = tokens(s, a)
    refute {:cast, sky} in options(lands(s, a, "Swamp", 5))
    assert {:cast, sky} in options(lands(s, a, "Swamp", 6))
  end

  test "Remnant pays for as much X as there's mana for, past ten" do
    {s, a, _} = table()
    {_, s} = put(s, a, "Remnant of the Rising Star")
    {bears, s} = give(s, a, "Grizzly Bears")
    s = s |> lands(a, "Forest", 14) |> cast(bears) |> settle() |> act!(:yes)
    assert hd(options(s)) == {:times, 12}
    s = s |> act!({:times, 12}) |> pay() |> settle()
    assert counters(s, the(s, a, "Grizzly Bears"), :p1p1) == 12
  end

  describe "the bot" do
    alias Doppelgang.Agents.Rules

    defp bots(s) do
      d = decision(s)
      {choice, _} = Rules.choose(Doppelgang.view(s, d.player), d, Rules.init(d.player, []))
      assert choice in d.options
      choice
    end

    test "takes the best card it's offered from the top, a land while it has few" do
      for {n, taken} <- [{1, "Forest"}, {6, "Weaver of Harmony"}] do
        {s, a, _} = table()
        s = State.update_player(s, a, &%{&1 | hand: []})

        s =
          Enum.reduce(["Shock", "Forest", "Fang of Shigeki", "Weaver of Harmony"], s, fn name,
                                                                                         s ->
            s |> on_top(a, name) |> elem(1)
          end)

        {commune, s} = give(s, a, "Commune with Spirits")
        s = s |> lands(a, "Forest", n) |> cast(commune) |> settle()
        {:take, [id]} = bots(s)
        assert Enum.find(decision(s).context.cards, &(&1.id == id)).card.name == taken
      end
    end

    test "takes a Spirit from Kura with lands enough, else lands" do
      for {n, mode} <- [{3, 0}, {7, 1}] do
        {s, a, _} = table()
        {kura, s} = put(s, a, "Kura, the Boundless Sky")
        s = State.update_player(s, a, &%{&1 | hand: []})
        s = s |> lands(a, "Swamp", n) |> hit(a, "Murder", kura) |> settle()
        assert bots(s) == {:modes, [mode]}
      end
    end

    test "crews with the creature it would miss least, and untaps what's tapped" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Serra Angel")
      {bears, s} = put(s, a, "Grizzly Bears")
      {colossus, s} = put(s, a, "Thundersteel Colossus")
      assert s |> act!({:activate, colossus, 0}) |> bots() == {:tap, bears}

      {seeker, s} = put(s, a, "Likeness of the Seeker")
      {elf, s} = put(s, b, "Llanowar Elves")
      {_, s} = put(s, a, "Forest")
      s = to_attacks(s)
      {tapped, s} = put(s, a, "Island", tapped: true)
      s = s |> attack([seeker]) |> block([{elf, seeker}]) |> settle()
      assert bots(s) == {:choose, tapped}
      assert s |> act!({:choose, tapped}) |> bots() == :done
    end
  end
end
