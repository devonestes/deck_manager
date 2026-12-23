defmodule Doppelgang.NeoAuditA2CreaturesTest do
  # Kamigawa: Neon Dynasty: the colourless, green and red creatures, artifacts and lands against
  # their official text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:target, {:permanent, id}}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp tapped?(s, id), do: State.permanent(s, id).tapped
  defp until(s, step), do: pass_until(s, &(&1.step == step and &1.turn == s.turn))
  defp empty(s, p), do: State.update_player(s, p, &%{&1 | hand: []})

  defp settle(s) do
    if s.pending != nil or s.stack == [], do: s, else: s |> act!(:pass) |> settle()
  end

  # An instant of `p`'s cast on `id`, whoever has priority.
  defp hit(s, p, name, id) do
    {card, s} = give(s, p, name)
    s = if s.priority == p, do: s, else: act!(s, :pass)
    cast(s, card, [{:permanent, id}])
  end

  describe "Thundersteel Colossus" do
    test "is a creature only once crewed, by creatures that came this turn too" do
      {s, a, b} = table()
      {colossus, s} = give(s, a, "Thundersteel Colossus")
      {bears, s} = put(s, a, "Grizzly Bears", summoning_sick: true)
      s = s |> rich(a) |> cast(colossus) |> settle()
      [%{id: colossus}] = mine(s, a, "Thundersteel Colossus")
      refute :creature in Characteristics.types(s, State.permanent(s, colossus))
      s = s |> activate(colossus, 0, [{:tap, bears}]) |> settle()
      assert tapped?(s, bears)
      assert size(s, colossus) == {7, 7}
      # Haste: it attacks the turn it came.
      s = until(s, :declare_attackers)
      {chump, s} = put(s, b, "Grizzly Bears")
      s = s |> act!({:attack, colossus}) |> act!(:done)
      s = pass_until(s, &(&1.pending != nil))
      s = s |> block([{chump, colossus}]) |> finish_combat(&List.last/1)
      refute on_battlefield?(s, chump)
      assert life(s, b) == 15
    end
  end

  describe "Towashi Guide-Bot" do
    test "its counter may go on itself, and its ability costs less for each modified creature" do
      {s, a, b} = table()
      {bot, s} = give(s, a, "Towashi Guide-Bot")
      {theirs, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      s = s |> lands(a, "Swamp", 4) |> cast(bot) |> settle()
      [%{id: bot}] = mine(s, a, "Towashi Guide-Bot")
      assert targets(s) == [{:permanent, bot}]
      refute {:permanent, theirs} in targets(s)
      s = s |> act!(perm(bot)) |> settle()
      assert size(s, bot) == {3, 2}

      s = pass_until(s, at(3, :main1))
      {_, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      cards = length(hand(s, a))
      s = s |> activate(bot, 0) |> settle()
      # {4} less {2}: itself and the Bears.
      assert Enum.count(s.battlefield, &(&1.controller == a and &1.tapped)) == 3
      assert length(hand(s, a)) == cards + 1
    end
  end

  test "Uncharted Haven: tapped, and mana of the chosen colour only" do
    {s, a, _} = table()
    {haven, s} = give(s, a, "Uncharted Haven")
    s = act!(s, {:play_land, haven})
    assert length(options(s)) == 5
    s = act!(s, Enum.find(options(s), &(&1 == {:colour, :G})) || List.last(options(s)))
    [land] = mine(s, a, "Uncharted Haven")
    assert land.tapped
    s = pass_until(s, at(3, :main1))
    mana = for {:activate, id, i} <- options(s), id == land.id, do: i
    assert length(mana) == 1
    # On the battlefield with no colour chosen it makes none (ruling).
    {other, s} = put(s, a, "Uncharted Haven")
    refute Enum.any?(options(s), &match?({:activate, ^other, _}, &1))
  end

  describe "Walking Skyscraper" do
    test "costs {1} less for each modified creature, whatever modifies it" do
      {s, a, b} = table()
      {sky, s} = give(s, a, "Walking Skyscraper")
      {_, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 3})
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Akki War Paint", attached_to: bears)
      {_, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      # Their Aura on yours is no modification.
      {elves, s} = put(s, a, "Fang of Shigeki")
      {_, s} = put(s, b, "Akki War Paint", attached_to: elves)
      short = lands(s, a, "Swamp", 5)
      refute {:cast, sky} in options(short)
      assert {:cast, sky} in options(lands(s, a, "Swamp", 6))
    end

    test "hexproof only while untapped" do
      {s, a, b} = table()
      {sky, s} = put(s, a, "Walking Skyscraper")
      s = pass_until(s, at(2, :main1))
      s = lands(s, b, "Swamp", 9)
      {murder, s} = give(s, b, "Murder")
      refute {:cast, murder} in options(s)
      tapped = State.update_permanent(s, sky, &%{&1 | tapped: true})
      s = act!(tapped, {:cast, murder})
      assert targets(s) == [{:permanent, sky}]
      # Untapped in response, the target's illegal.
      s = pay(s) |> State.update_permanent(sky, &%{&1 | tapped: false}) |> settle()
      assert on_battlefield?(s, sky)
    end
  end

  describe "Bamboo Grove Archer" do
    test "defender; channel destroys a creature with flying, checked again" do
      {s, a, b} = table()
      {archer, s} = put(s, a, "Bamboo Grove Archer")
      {card, s} = give(s, a, "Bamboo Grove Archer")
      {_, s} = put(s, b, "Grizzly Bears")
      s = rich(s, a)
      # No target, no discard (ruling).
      refute {:activate_in_hand, card, 0} in options(s)
      {angel, s} = put(s, b, "Serra Angel")
      s = act!(s, {:activate_in_hand, card, 0})
      assert targets(s) == [{:permanent, angel}]
      s = s |> act!(perm(angel)) |> pay()
      assert "Bamboo Grove Archer" in graveyard(s, a)
      s = settle(s)
      refute on_battlefield?(s, angel)
      s = pass_until(s, &(&1.turn == 3 and &1.step in [:declare_attackers, :main2]))
      refute {:attack, archer} in options(s)
    end
  end

  test "Bearer of Memory: a counter for good, trample for the turn, enchantment creatures only" do
    {s, a, b} = table()
    {bearer, s} = put(s, a, "Bearer of Memory")
    {_, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Oblivion Ring")
    {fang, s} = put(s, b, "Fang of Shigeki")
    s = s |> rich(a) |> act!({:activate, bearer, 0})
    assert Enum.sort(targets(s)) == [{:permanent, bearer}, {:permanent, fang}]
    s = s |> act!(perm(bearer)) |> pay() |> settle()
    assert size(s, bearer) == {4, 3} and has?(s, bearer, :trample)
    s = pass_until(s, at(2, :main1))
    assert size(s, bearer) == {4, 3}
    refute has?(s, bearer, :trample)
  end

  describe "Blossom Prancer" do
    defp prancer(cards) do
      {s, a, _} = table()
      s = Enum.reduce(cards, s, &(on_top(&2, a, &1) |> elem(1)))
      {prancer, s} = give(s, a, "Blossom Prancer")
      {s |> rich(a) |> cast(prancer) |> settle(), a}
    end

    test "an enchantment goes to hand and no life is gained" do
      {s, a} = prancer(["Shock", "Oblivion Ring", "Grizzly Bears", "Shock", "Shock"])
      assert decision(s).kind == :dig
      take = Enum.find(decision(s).context.cards, &(&1.card.name == "Oblivion Ring")).id
      yes = s |> act!({:take, [take]}) |> settle()
      assert "Oblivion Ring" in hand(yes, a) and life(yes, a) == 20
      no = s |> act!({:take, []}) |> settle()
      assert life(no, a) == 24
      last = no |> State.player(a) |> Map.get(:library) |> Enum.take(-5)
      assert Enum.count(last, &(&1.card.name == "Shock")) == 3
    end

    test "none there: 4 life; with an empty library too" do
      {s, a} = prancer(List.duplicate("Shock", 5))
      assert s |> finish() |> life(a) == 24

      {s, a, _} = table()
      s = State.update_player(s, a, &%{&1 | library: []})
      {prancer, s} = give(s, a, "Blossom Prancer")
      s = s |> rich(a) |> cast(prancer) |> finish()
      assert life(s, a) == 24
    end
  end

  test "Fang of Shigeki kills what it fights; Generous Visitor's counter goes on any creature" do
    {s, a, b} = table()
    {visitor, s} = put(s, a, "Generous Visitor")
    {angel, s} = put(s, b, "Serra Angel")
    {fang, s} = give(s, a, "Fang of Shigeki")
    s = s |> rich(a) |> cast(fang)
    # It triggers as the spell is cast: Fang isn't there yet.
    assert Enum.sort(targets(s)) == [{:permanent, visitor}, {:permanent, angel}]
    s = s |> act!(perm(visitor))
    assert length(s.stack) == 2
    s = settle(s)
    assert size(s, visitor) == {2, 2}
    [%{id: fang}] = mine(s, a, "Fang of Shigeki")
    s = s |> to_attacks() |> attack([fang]) |> block([{angel, fang}]) |> finish_combat()
    refute on_battlefield?(s, angel) or on_battlefield?(s, fang)
  end

  describe "Geothermal Kami" do
    test "returns an enchantment of yours, an opponent's Aura on it not, for 3 life" do
      {s, a, b} = table()
      {ring, s} = put(s, a, "Akki Ember-Keeper")
      {theirs, s} = put(s, b, "Akki Ember-Keeper")
      {kami, s} = give(s, a, "Geothermal Kami")
      s = s |> rich(a) |> cast(kami) |> settle()
      no = s |> act!(:no) |> finish()
      assert life(no, a) == 20 and on_battlefield?(no, ring)
      yes = s |> act!(:yes) |> finish()
      assert life(yes, a) == 23 and on_battlefield?(yes, theirs)
      assert "Akki Ember-Keeper" in hand(yes, a)
    end

    test "with none there's nothing to do" do
      {s, a, _} = table()
      {kami, s} = give(s, a, "Geothermal Kami")
      s = s |> rich(a) |> cast(kami) |> finish()
      assert life(s, a) == 20
    end
  end

  describe "Heir of the Ancient Fang" do
    test "a counter only with a modified creature of yours, not theirs" do
      for {who, attrs, size} <- [
            {:you, [counters: %{p1p1: 1}], {3, 4}},
            {:you, [counters: %{lore: 1}], {3, 4}},
            {:you, [], {2, 3}},
            {:them, [counters: %{p1p1: 1}], {2, 3}}
          ] do
        {s, a, b} = table()
        {_, s} = put(s, if(who == :you, do: a, else: b), "Grizzly Bears", attrs)
        {heir, s} = give(s, a, "Heir of the Ancient Fang")
        s = s |> rich(a) |> cast(heir) |> settle()
        [%{id: heir}] = mine(s, a, "Heir of the Ancient Fang")
        assert size(s, heir) == size
      end
    end
  end

  describe "Jukai Preserver" do
    test "enters with a counter for a creature; channel for up to two of yours" do
      {s, a, b} = table()
      {preserver, s} = give(s, a, "Jukai Preserver")
      {one, s} = put(s, a, "Grizzly Bears")
      {two, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = rich(s, a)
      channel = act!(s, {:activate_in_hand, preserver, 0})
      refute {:permanent, theirs} in targets(channel)
      channel = act!(channel, perm(one))
      refute perm(one) in options(channel)
      both = channel |> act!(perm(two)) |> pay()
      done = settle(both)
      assert size(done, one) == {3, 3} and size(done, two) == {3, 3}
      # One dies in response: the other still gets its counter.
      left = both |> rich(b) |> hit(b, "Murder", one) |> settle()
      refute on_battlefield?(left, one)
      assert size(left, two) == {3, 3}
      just = channel |> act!(:no_target) |> pay() |> settle()
      assert size(just, one) == {3, 3} and size(just, two) == {2, 2}
    end
  end

  test "Jukai Trainee gets +1/+1 once each time it blocks or becomes blocked" do
    {s, a, b} = table()
    {trainee, s} = put(s, a, "Jukai Trainee")
    {one, s} = put(s, b, "Jukai Trainee")
    {two, s} = put(s, b, "Jukai Trainee")
    s = s |> to_attacks() |> attack([trainee]) |> block([{one, trainee}, {two, trainee}])
    s = settle(s)
    # Blocked by two, once.
    assert size(s, trainee) == {3, 3}
    assert size(s, one) == {3, 3} and size(s, two) == {3, 3}
    s = s |> finish_combat() |> pass_until(at(4, :upkeep))
    for id <- [trainee, one, two], on_battlefield?(s, id), do: assert(size(s, id) == {2, 2})
  end

  describe "Kappa Tech-Wrecker" do
    test "the counter off, when it hits, exiles an artifact or enchantment of that player's" do
      {s, a, b} = table()
      {kappa, s} = give(s, a, "Kappa Tech-Wrecker")
      {stone, s} = put(s, b, "Mind Stone")
      {own, s} = put(s, a, "Mind Stone")
      s = s |> rich(a) |> cast(kappa) |> settle()
      [%{id: kappa}] = mine(s, a, "Kappa Tech-Wrecker")
      assert counters(s, kappa, :deathtouch) == 1 and has?(s, kappa, :deathtouch)
      s = s |> to_attacks() |> attack([kappa])
      s = pass_until(s, &(&1.pending != nil))
      assert decision(s).kind == :may
      no = s |> act!(:no) |> settle()
      assert has?(no, kappa, :deathtouch) and on_battlefield?(no, stone)
      s = act!(s, :yes)
      refute has?(s, kappa, :deathtouch)
      assert targets(s) == [{:permanent, stone}]
      refute {:permanent, own} in targets(s)
      s = s |> act!(perm(stone)) |> settle()
      assert [%{card: %{name: "Mind Stone"}}] = State.player(s, b).exile

      # The counter's gone: nothing more to remove.
      {_, s} = put(s, b, "Mind Stone")
      s = pass_until(s, &(&1.turn == 5 and &1.step == :declare_attackers)) |> attack([kappa])
      s = finish_combat(s)
      assert length(mine(s, b, "Mind Stone")) == 1
    end
  end

  describe "Kodama of the West Tree" do
    test "modified creatures have trample, itself too, and fetch a tapped basic land" do
      {s, a, b} = table()
      {kodama, s} = put(s, a, "Kodama of the West Tree")
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {plain, s} = put(s, a, "Grizzly Bears")
      {theirs, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      assert has?(s, bears, :trample)
      refute has?(s, kodama, :trample) or has?(s, plain, :trample) or has?(s, theirs, :trample)

      s = s |> to_attacks() |> attack([kodama, bears, plain])
      s = block(s, []) |> pass_until(&(&1.pending != nil or &1.step == :end_of_combat))
      assert decision(s).kind == :search
      s = s |> act!(hd(options(s))) |> finish()
      # Only the modified one's damage.
      assert [%{tapped: true}] = mine(s, a, "Plains")
      s = State.update_permanent(s, kodama, &%{&1 | counters: %{p1p1: 1}})
      assert has?(s, kodama, :trample)
    end

    test "a Vehicle with a counter that isn't a creature has none; crewed it has" do
      {s, a, _} = table()
      {_, s} = put(s, a, "Kodama of the West Tree")
      {copter, s} = put(s, a, "Smuggler's Copter", counters: %{p1p1: 1})
      refute has?(s, copter, :trample)
      s = act!(s, {:activate, copter, 0})
      s = s |> act!(hd(options(s))) |> settle()
      assert has?(s, copter, :trample)
    end
  end

  describe "Kura, the Boundless Sky" do
    defp kura(fetch \\ []) do
      {s, a, b} = table()
      {kura, s} = put(s, a, "Kura, the Boundless Sky")
      s = Enum.reduce(fetch, s, &(on_top(&2, a, &1) |> elem(1)))
      s = s |> lands(a, "Swamp", 5) |> hit(a, "Murder", kura) |> settle()
      {s, a, b}
    end

    test "up to three land cards of any kind" do
      {s, a, _} = kura(["Uncharted Haven", "Shock"])
      s = act!(s, {:modes, [0]})
      s = settle(s)
      n = length(hand(s, a))
      assert :fail_to_find in options(s)
      s = finish(s)
      assert length(hand(s, a)) == n + 3
      refute "Shock" in hand(s, a)
    end

    test "a Spirit as big as the lands you had: a token with a fixed size" do
      {s, a, _} = kura()
      s = s |> act!({:modes, [1]}) |> settle()
      [spirit] = tokens(s, a)
      assert size(s, spirit.id) == {5, 5}
      assert Characteristics.colours(s, spirit) == [:G]
      s = lands(s, a, "Forest", 2)
      assert size(s, spirit.id) == {5, 5}
    end
  end

  describe "Orochi Merge-Keeper" do
    test "two mana while modified, and it may still make one" do
      {s, a, _} = table()
      {orochi, s} = put(s, a, "Orochi Merge-Keeper")
      abilities = fn s -> for {:activate, ^orochi, i} <- options(s), do: i end
      assert length(abilities.(s)) == 1
      {_, s} = put(s, a, "Akki War Paint", attached_to: orochi)
      assert length(abilities.(s)) == 2
    end
  end

  describe "Spring-Leaf Avenger" do
    test "ninjutsu, and returns a permanent card" do
      {s, a, b} = table()
      {elf, s} = put(s, a, "Fang of Shigeki")
      s = s |> rich(a) |> to_attacks()
      {avenger, s} = give(s, a, "Spring-Leaf Avenger")
      {shock, s} = in_graveyard(s, a, "Shock")
      {land, s} = in_graveyard(s, a, "Forest")
      {saga, s} = in_graveyard(s, a, "Tales of Master Seshiro")
      {theirs, s} = in_graveyard(s, b, "Forest")
      refute {:activate_in_hand, avenger, 0} in options(s)
      s = attack(s, [elf]) |> pass_until(&(&1.step == :declare_blockers and &1.priority == a))
      s = act!(s, {:activate_in_hand, avenger, 0}) |> act!({:return, elf}) |> pay() |> settle()
      [ninja] = mine(s, a, "Spring-Leaf Avenger")
      assert ninja.tapped
      s = pass_until(s, &(&1.pending != nil))
      assert life(s, b) == 14
      assert Enum.sort(targets(s)) == Enum.sort([{:card, land}, {:card, saga}])
      refute {:card, shock} in targets(s) or {:card, theirs} in targets(s)
      s = s |> act!({:target, {:card, saga}}) |> settle()
      assert "Tales of Master Seshiro" in hand(s, a)
    end
  end

  describe "Akki Ember-Keeper" do
    test "a Spirit for each nontoken modified creature of yours that dies, itself too" do
      {s, a, b} = table()
      {keeper, s} = put(s, a, "Akki Ember-Keeper", counters: %{p1p1: 1})
      {bears, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Akki War Paint", attached_to: bears)
      {_, s} = put(s, a, "Grizzly Bears")
      {_, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1}, token: true)
      {_, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      {wrath, s} = give(s, a, "Day of Judgment")
      s = s |> rich(a) |> cast(wrath) |> finish()
      refute on_battlefield?(s, keeper)
      # The keeper and the Bears with an Aura, as they last were.
      assert length(tokens(s, a)) == 2
      assert Enum.all?(tokens(s, a), &(Characteristics.colours(s, &1) == []))
    end
  end

  describe "Akki Ronin" do
    test "a Samurai or Warrior attacking alone: discard, then draw" do
      {s, a, _} = table()
      {ronin, s} = put(s, a, "Akki Ronin")
      {bears, s} = put(s, a, "Grizzly Bears")
      s = s |> empty(a) |> to_attacks()
      {_, s} = give(empty(s, a), a, "Shock")
      alone = s |> act!({:attack, ronin}) |> act!(:done) |> settle()
      no = alone |> act!(:no) |> settle()
      assert hand(no, a) == ["Shock"]
      yes = alone |> act!(:yes) |> finish(&hd(&1.options))
      assert graveyard(yes, a) == ["Shock"] and hand(yes, a) == ["Plains"]
      two = s |> act!({:attack, ronin}) |> act!({:attack, bears}) |> act!(:done)
      assert two.stack == []
      bear = s |> act!({:attack, bears}) |> act!(:done)
      assert bear.stack == []
      # With nothing to discard there's nothing to draw.
      none = s |> empty(a) |> act!({:attack, ronin}) |> act!(:done) |> finish(&hd(&1.options))
      assert hand(none, a) == []
    end
  end

  describe "Atsushi, the Blazing Sky" do
    test "two cards to play until the end of your next turn" do
      {s, a, _} = table()
      {atsushi, s} = put(s, a, "Atsushi, the Blazing Sky")
      {_, s} = on_top(s, a, "Shock")
      {_, s} = on_top(s, a, "Forest")
      s = s |> rich(a) |> hit(a, "Murder", atsushi) |> settle()
      s = s |> act!({:modes, [0]}) |> settle()
      [x, y] = State.player(s, a).exile
      playable = fn s -> Enum.count(options(s), &(inspect(&1) =~ ~r/\b(#{x.id}|#{y.id})\b/)) end
      assert playable.(s) == 2
      assert playable.(pass_until(s, at(3, :main1))) == 2
      # Turn 2 is the opponent's: the instant only.
      theirs = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == a))
      assert playable.(theirs) == 1
      assert playable.(pass_until(s, at(5, :main1))) == 0
    end

    test "or three Treasures" do
      {s, a, _} = table()
      {atsushi, s} = put(s, a, "Atsushi, the Blazing Sky")
      s = s |> rich(a) |> hit(a, "Murder", atsushi) |> settle()
      s = s |> act!({:modes, [1]}) |> settle()
      assert length(mine(s, a, "Treasure")) == 3
    end
  end

  describe "Experimental Synthesizer" do
    test "a card as it enters and as it leaves, this turn only; the Samurai as a sorcery" do
      {s, a, _} = table()
      {synth, s} = give(s, a, "Experimental Synthesizer")
      s = s |> rich(a) |> cast(synth) |> settle()
      assert length(State.player(s, a).exile) == 1
      [%{id: synth}] = mine(s, a, "Experimental Synthesizer")
      # A Plains: the turn's land.
      [land] = State.player(s, a).exile
      s = act!(s, Enum.find(options(s), &(inspect(&1) =~ ~r/play.*\b#{land.id}\b/)))
      s = s |> activate(synth, 0)
      s = settle(s)
      assert length(State.player(s, a).exile) == 1
      [samurai] = tokens(s, a)
      assert size(s, samurai.id) == {2, 2} and has?(s, samurai.id, :vigilance)
      assert Characteristics.colours(s, samurai) == [:W]
      [card] = State.player(s, a).exile
      s = pass_until(s, at(3, :main1))
      refute Enum.any?(options(s), &(inspect(&1) =~ ~r/\b#{card.id}\b/))
    end
  end

  describe "Goro-Goro, Disciple of Ryusei" do
    test "haste for those there; a Dragon only with an attacking modified creature" do
      {s, a, _} = table()
      {goro, s} = put(s, a, "Goro-Goro, Disciple of Ryusei")
      {bears, s} = put(s, a, "Grizzly Bears", summoning_sick: true, counters: %{p1p1: 1})
      s = s |> rich(a)
      s = s |> activate(goro, 0) |> settle()
      assert has?(s, bears, :haste)
      {late, s} = put(s, a, "Grizzly Bears", summoning_sick: true)
      refute has?(s, late, :haste)
      refute {:activate, goro, 1} in options(s)
      s = until(s, :declare_attackers)
      s = s |> act!({:attack, bears}) |> act!(:done)
      assert {:activate, goro, 1} in options(s)
      s = s |> activate(goro, 1) |> settle()
      [dragon] = tokens(s, a)
      assert size(s, dragon.id) == {5, 5} and has?(s, dragon.id, :flying)
      assert Characteristics.colours(s, dragon) == [:R]
    end
  end
end
