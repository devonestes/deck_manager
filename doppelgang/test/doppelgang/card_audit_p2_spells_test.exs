defmodule Doppelgang.CardAuditP2SpellsTest do
  # Instants, sorceries and enchantments of the Pauper Cube against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.CardAudit
  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp no_hand(s, p), do: State.update_player(s, p, &%{&1 | hand: []})
  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp tokens(s, p), do: for(o <- s.battlefield, o.token, o.controller == p, do: o)
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp modes(s), do: Enum.sort(for {:modes, m} <- options(s), do: m)
  defp plays(s), do: for({k, _} = o <- options(s), k in [:play_exiled_land], do: o)

  defp castable(s, p) do
    ids = for o <- State.player(s, p).exile, do: o.id
    for o <- options(s), is_tuple(o), elem(o, 0) in [:cast, :cast_with], elem(o, 1) in ids, do: o
  end

  # Whatever is asked: the first of `wanted` on offer, else the first option.
  defp prefer(wanted), do: fn d -> Enum.find(wanted, hd(d.options), &(&1 in d.options)) end

  defp drive(s, stop?, wanted), do: play_until(s, stop?, prefer(wanted))

  defp cast_all(s, id, wanted) do
    s = act!(s, {:cast, id})
    drive_casting(s, wanted)
  end

  defp drive_casting(%{pending: nil} = s, _), do: s

  defp drive_casting(s, wanted),
    do: s |> act!(prefer(wanted).(decision(s))) |> drive_casting(wanted)

  describe "Journey to Nowhere" do
    test "any creature, back under its owner's control as it leaves" do
      {s, a, b} = table()
      {x, s} = put(s, a, "Grizzly Bears", owner: b, counters: %{p1p1: 1})
      {j, s} = give(s, a, "Journey to Nowhere")
      s = s |> lands(a, "Plains", 2) |> cast(j)
      s = s |> pass_until(&(&1.pending != nil)) |> act!(permanent(x))
      [%{id: journey}] = mine(s, a, "Journey to Nowhere")
      done = finish(s)
      assert exile(done, b) == ["Grizzly Bears"]
      back = done |> buried(journey) |> act!(:pass) |> finish()
      assert [%{counters: c}] = mine(back, b, "Grizzly Bears")
      assert c == %{} and exile(back, b) == []
      # Gone first, the creature is exiled for good.
      lost = s |> buried(journey) |> act!(:pass) |> finish() |> play_until(at(2, :main1))
      assert exile(lost, b) == ["Grizzly Bears"] and mine(lost, b, "Grizzly Bears") == []
    end
  end

  describe "Tortured Existence" do
    test "not the card it discards; no creature card in the graveyard, no ability" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Tortured Existence")
      {_, s} = give(no_hand(s, a), a, "Gravedigger")
      s = lands(s, a, "Swamp", 1)
      assert activations(s, id) == []
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      s = act!(s, {:activate, id, 0})
      s = if decision(s).kind == :target, do: act!(s, hd(options(s))), else: s
      s = s |> drive_casting([]) |> finish()
      assert hand(s, a) == ["Grizzly Bears"] and graveyard(s, a) == ["Gravedigger"] and bears
    end

    test "a noncreature card can't pay" do
      {s, a, _} = table()
      {id, s} = put(s, a, "Tortured Existence")
      {_, s} = give(no_hand(s, a), a, "Doom Blade")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      assert s |> lands(a, "Swamp", 1) |> activations(id) == []
    end
  end

  describe "Auras" do
    test "Captured by Lagacs: no attack or block; support on two others or on the host" do
      {s, a, b} = table()
      {host, s} = put(s, b, "Grizzly Bears")
      {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Mother Bear"])
      {aura, s} = give(s, a, "Captured by Lagacs")
      s = s |> lands(a, "Plains", 2) |> lands(a, "Forest", 1) |> cast(aura, [{:permanent, host}])
      s = pass_until(s, &(&1.pending != nil))
      assert permanent(host) in options(s)
      s = s |> act!(permanent(x))
      refute permanent(x) in options(s)
      s = s |> act!(permanent(y)) |> finish()
      assert {counters(s, x, :p1p1), counters(s, y, :p1p1)} == {1, 1}
      assert has?(s, host, :cant_attack) and has?(s, host, :cant_block)
      s = pass_until(s, &(&1.turn == 2 and &1.step in [:declare_attackers, :end_of_combat]))
      assert s.attackers == [] and not match?({:declare_attackers, _, _}, s.pending)
    end

    test "Faith's Fetters: 4 life; mana abilities go on, others not; any permanent" do
      {s, a, b} = table()
      {land, s} = put(s, b, "Tranquil Landscape")
      {ornament, s} = put(s, b, "Bonder's Ornament")
      s = lands(s, b, "Plains", 4)

      for {id, able} <- [{land, [0]}, {ornament, [0, 1, 2, 3, 4]}] do
        {aura, s} = give(s, a, "Faith's Fetters")
        s = s |> lands(a, "Plains", 4) |> cast(aura, [{:permanent, id}]) |> finish()
        assert life(s, a) == 24
        s = pass_until(s, &(&1.turn == 2 and &1.step == :main1))
        assert activations(s, id) == able
      end

      {aura, s} = give(s, a, "Faith's Fetters")
      s = s |> lands(a, "Plains", 4) |> cast(aura, [{:permanent, land}]) |> buried(land)
      s = finish(s)
      assert life(s, a) == 20 and graveyard(s, a) == ["Faith's Fetters"]
    end

    test "Petrify: artifact or creature, mana abilities stopped too; equipment still works" do
      {s, a, b} = table()
      {forest, s} = put(s, b, "Forest")
      {priest, s} = put(s, b, "Priest of Titania")
      {split, s} = put(s, b, "Bonesplitter")
      s = State.set_attached(s, split, priest)
      {p1, s} = give(s, a, "Petrify")
      {p2, s} = give(s, a, "Petrify")
      s = s |> lands(a, "Plains", 4) |> act!({:cast, p1})
      refute permanent(forest) in options(s)
      s = s |> act!(permanent(priest)) |> pay() |> finish()
      s = s |> cast(p2, [{:permanent, split}]) |> finish()
      s = pass_until(s, at(2, :main1))
      assert activations(s, priest) == [] and activations(s, split) == []
      assert size(s, priest) == {3, 1}
    end

    test "Unable to Scream: a 0/2 Toy artifact creature without abilities, counters on top" do
      {s, a, b} = table()
      {wurm, s} = put(s, b, "Bramble Wurm", counters: %{p1p1: 1})
      {aura, s} = give(s, a, "Unable to Scream")
      s = s |> lands(a, "Island", 1) |> cast(aura, [{:permanent, wurm}]) |> finish()
      o = State.permanent(s, wurm)

      assert size(s, wurm) == {1, 3} and
               Enum.to_list(Characteristics.keywords(s, o)) == [:cant_turn_face_up]

      assert Enum.sort(Characteristics.types(s, o)) == [:artifact, :creature]
      assert Enum.sort(Characteristics.subtypes(s, o)) == [:toy, :wurm]
      assert Characteristics.colours(s, o) == [:G]
      # What it gains later it has; the Aura gone, it's itself.
      later = State.add_effect(s, wurm, %{keywords: [:deathtouch]})
      assert has?(later, wurm, :deathtouch)
      s = buried(s, hd(mine(s, a, "Unable to Scream")).id)
      assert size(s, wurm) == {8, 7} and has?(s, wurm, :reach)
    end
  end

  describe "Apostle's Blessing" do
    test "2 life for {W/P}; protection chosen as it resolves; Equipment falls off" do
      {s, a, b} = table()
      {[bears, split], s} = put_all(s, a, ["Grizzly Bears", "Bonesplitter"])
      {theirs, s} = put(s, b, "Grizzly Bears")
      s = State.set_attached(s, split, bears)
      {id, s} = give(s, a, "Apostle's Blessing")
      s = s |> lands(a, "Mountain", 1) |> act!({:cast, id})
      assert Enum.sort(options(s)) == Enum.sort([permanent(bears), permanent(split)])
      refute permanent(theirs) in options(s)
      s = s |> act!(permanent(bears)) |> pay()
      assert life(s, a) == 18
      s = settle(s)
      assert decision(s).kind == :choose_quality and length(options(s)) == 6
      art = s |> act!({:choose, :artifacts}) |> finish()
      assert State.permanent(art, split).attached_to == nil
      black = s |> act!({:choose, {:colour, :B}}) |> finish()
      assert State.permanent(black, split).attached_to == bears
      {blade, black} = give(black, b, "Doom Blade")
      black = black |> lands(b, "Swamp", 2) |> act!(:pass) |> act!({:cast, blade})
      refute permanent(bears) in options(black)
      assert permanent(theirs) in options(black)
    end
  end

  describe "Candy Grapple" do
    test "-3/-3, or -5/-5 for an artifact, enchantment or token" do
      {s, a, b} = table()
      {wurm, s} = put(s, b, "Bramble Wurm")
      {[split, bears], s} = put_all(s, a, ["Bonesplitter", "Grizzly Bears"])
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {id, s} = give(s, a, "Candy Grapple")
      s = lands(s, a, "Swamp", 2)
      plain = s |> cast_all(id, [:no_bargain, permanent(wurm)]) |> finish()
      assert size(plain, wurm) == {4, 3} and on_battlefield?(plain, split)
      t = act!(s, {:cast, id})
      t = drive_casting_until(t, :sacrifice, [:bargain, permanent(wurm)])
      assert Enum.sort(options(t)) == Enum.sort([{:sacrifice, split}, {:sacrifice, token}])
      t = t |> act!({:sacrifice, split}) |> drive_casting([]) |> finish()
      assert size(t, wurm) == {2, 1} and on_battlefield?(t, bears)
    end

    defp drive_casting_until(s, kind, wanted) do
      if asked?(s, kind),
        do: s,
        else: s |> act!(prefer(wanted).(decision(s))) |> drive_casting_until(kind, wanted)
    end
  end

  describe "counterspells" do
    setup do
      {s, a, b} = table()
      {bears, s} = give(s, a, "Grizzly Bears")
      {study, s} = give(s, a, "Quick Study")
      s = s |> lands(a, "Forest", 2) |> lands(a, "Island", 3)
      %{s: s, a: a, b: b, bears: bears, study: study}
    end

    test "Condescend: X or not, scry 2 either way; its target gone, no scry", c do
      {id, s} = give(c.s, c.b, "Condescend")
      s = s |> lands(c.b, "Island", 3) |> cast(c.bears) |> act!(:pass)
      s = s |> act!({:cast, id})
      s = drive_casting(s, [{:x, 2}, top_spell_named(s, "Grizzly Bears")])
      s = drive(s, &(&1.pending != nil), [])
      assert decision(s).kind == :pay_unless and decision(s).player == c.a
      paid = s |> act!(Enum.find(options(s), &(&1 != :decline)))
      paid = drive_kind(paid, :pay_unless)
      assert decision(paid).kind == :scry and decision(paid).player == c.b
      assert [_] = paid |> finish() |> mine(c.a, "Grizzly Bears")
      s = act!(s, :decline)
      assert decision(s).kind == :scry
      assert graveyard(finish(s), c.a) == ["Grizzly Bears"]
    end

    defp drive_kind(s, kind),
      do:
        if(asked?(s, kind),
          do: s |> act!(Enum.find(options(s), &(&1 != :decline))) |> drive_kind(kind),
          else: s
        )

    defp top_spell_named(s, name),
      do: {:target, {:spell, Enum.find(s.stack, &(&1.card.name == name)).id}}

    test "Condescend can't be cast with no other spell; Remove Soul only on creature spells", c do
      {cond_, s} = give(c.s, c.b, "Condescend")
      {soul, s} = give(s, c.b, "Remove Soul")
      s = lands(s, c.b, "Island", 4)
      idle = act!(s, :pass)
      refute about?(idle, cond_) or about?(idle, soul)
      study = s |> cast(c.study) |> act!(:pass)
      assert about?(study, cond_) and not about?(study, soul)
      s = s |> cast(c.bears) |> act!(:pass) |> act!({:cast, soul})
      s = s |> act!(top_spell_named(s, "Grizzly Bears")) |> pay() |> finish()
      assert graveyard(s, c.a) == ["Grizzly Bears"]
    end

    test "Phantom Interference: one or both modes, each with its cost", c do
      {id, s} = give(c.s, c.b, "Phantom Interference")
      s = lands(s, c.b, "Island", 2)
      idle = act!(s, :pass)
      refute about?(idle, id)
      s = lands(s, c.b, "Island", 2)
      alone = s |> act!(:pass) |> act!({:cast, id})
      assert decision(alone).kind != :choose_modes or modes(alone) == [[0]]
      alone = alone |> drive_casting([]) |> finish()
      assert [spirit] = tokens(alone, c.b)
      assert Characteristics.power_toughness(alone, spirit) == {2, 2}
      assert Characteristics.colours(alone, spirit) == [:W] and has?(alone, spirit.id, :flying)
      four = s |> cast(c.bears) |> act!(:pass) |> act!({:cast, id})
      assert modes(four) == [[0], [1]]
      s = s |> lands(c.b, "Island", 1) |> cast(c.bears) |> act!(:pass) |> act!({:cast, id})
      assert modes(s) == [[0], [0, 1], [1]]
      s = drive_casting(s, [{:modes, [0, 1]}, top_spell_named(s, "Grizzly Bears")])
      assert Enum.all?(mine(s, c.b, "Island"), & &1.tapped)
      s = settle(s)
      s = if s.pending, do: s |> act!(:decline) |> finish(), else: finish(s)
      assert length(tokens(s, c.b)) == 1 and graveyard(s, c.a) == ["Grizzly Bears"]
    end

    test "Izzet Charm: each mode; not a creature spell; draws before it discards", c do
      {id, s} = give(c.s, c.b, "Izzet Charm")
      s = s |> lands(c.b, "Island", 1) |> lands(c.b, "Mountain", 1)
      t = s |> cast(c.bears) |> act!(:pass) |> act!({:cast, id})
      assert decision(t).kind != :choose_modes or modes(t) == [[2]]
      t = s |> cast(c.study) |> act!(:pass) |> act!({:cast, id})
      assert modes(t) == [[0], [2]]
      t = drive_casting(t, [{:modes, [0]}]) |> settle()
      assert t |> act!(:decline) |> finish() |> graveyard(c.a) == ["Quick Study"]
      t = s |> no_hand(c.b) |> give_back(c.b) |> cast(c.study) |> act!(:pass)
      charm = Enum.find(State.hand(t, c.b), &(&1.card.name == "Izzet Charm")).id
      t = t |> act!({:cast, charm}) |> drive_casting([{:modes, [2]}]) |> settle()
      assert length(hand(t, c.b)) == 2
      t = finish(t)
      assert hand(t, c.b) == [] and length(graveyard(t, c.b)) == 3
    end

    defp give_back(s, p), do: s |> give(p, "Izzet Charm") |> elem(1)

    test "Soul Manipulation: either or both; not the creature it counters", c do
      {id, s} = give(c.s, c.a, "Soul Manipulation")
      s = s |> lands(c.a, "Swamp", 1)
      refute about?(s, id)
      s = cast(s, c.bears)
      # Your own spell countered, with nothing in the graveyard yet: only the first mode.
      t = act!(s, {:cast, id})
      assert decision(t).kind != :choose_modes or modes(t) == [[0]]
      {digger, s} = in_graveyard(s, c.a, "Gravedigger")
      t = act!(s, {:cast, id})
      assert modes(t) == [[0], [0, 1], [1]]

      t =
        t
        |> drive_casting([{:modes, [0, 1]}, top_spell_named(s, "Grizzly Bears")])
        |> finish()

      assert digger && Enum.sort(graveyard(t, c.a)) == ["Grizzly Bears", "Soul Manipulation"]
      assert "Gravedigger" in hand(t, c.a)
    end
  end

  test "Doom Blade: not a black one, though an artifact" do
    {s, a, b} = table()
    {[bears, skirge], s} = put_all(s, b, ["Grizzly Bears", "Vault Skirge"])
    {id, s} = give(s, a, "Doom Blade")
    s = s |> lands(a, "Swamp", 2) |> act!({:cast, id})
    assert options(s) == [permanent(bears)] and skirge
    refute s |> act!(permanent(bears)) |> pay() |> finish() |> on_battlefield?(bears)
  end

  describe "Ghostly Flicker" do
    test "two of yours, different, back under your control as new objects, sick and untapped" do
      {s, a, b} = table()
      {stolen, s} = put(s, a, "Gravedigger", owner: b, tapped: true, counters: %{p1p1: 1})
      {land, s} = put(s, a, "Rakdos Carnarium", tapped: true)
      {_, s} = put(s, b, "Grizzly Bears")
      {_, s} = in_graveyard(s, a, "Grizzly Bears")
      {id, s} = give(s, a, "Ghostly Flicker")
      s = s |> lands(a, "Island", 3) |> act!({:cast, id}) |> act!(permanent(stolen))
      refute permanent(stolen) in options(s)
      s = s |> act!(permanent(land)) |> pay()
      s = drive(s, &(&1.pending == nil and &1.stack == []), [:yes])
      assert [%{tapped: false, summoning_sick: true, counters: c}] = mine(s, a, "Gravedigger")
      assert c == %{} and "Grizzly Bears" in hand(s, a)
      assert length(for(o <- s.battlefield, o.controller == a, :land in o.card.types, do: o)) == 3
    end

    test "one gone, the other still flickers; a token doesn't come back; needs two" do
      {s, a, _} = table()
      {[x], s} = put_all(s, a, ["Grizzly Bears"])
      {token, s} = put(s, a, "Grizzly Bears", token: true)
      {id, s} = give(s, a, "Ghostly Flicker")
      s = s |> lands(a, "Island", 3) |> act!({:cast, id})
      s = s |> act!(permanent(x)) |> act!(permanent(token)) |> pay()
      gone = s |> buried(x) |> finish()
      assert mine(gone, a, "Grizzly Bears") == []
      assert [%{token: false}] = s |> finish() |> mine(a, "Grizzly Bears")
    end

    test "both are exiled before either returns, and enter together" do
      {s, a, _} = table()
      # Evolve sees what enters with it; each Experiment One is 1/1 again.
      {[one, pegasus], s} = put_all(s, a, ["Experiment One", "Stormfront Pegasus"])

      for order <- [[one, pegasus], [pegasus, one]] do
        {id, s} = give(s, a, "Ghostly Flicker")
        s = s |> lands(a, "Island", 3) |> cast(id, Enum.map(order, &{:permanent, &1}))
        s = finish(s)
        [%{id: new}] = mine(s, a, "Experiment One")
        assert counters(s, new, :p1p1) == 1
      end
    end
  end

  describe "red spells" do
    test "Goblin Surprise: +2/+0 for all of yours, or two red Goblins" do
      {s, a, b} = table()
      {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Mother Bear"])
      {z, s} = put(s, b, "Grizzly Bears")
      {id, s} = give(s, a, "Goblin Surprise")
      s = s |> lands(a, "Mountain", 3) |> act!({:cast, id})
      assert modes(s) == [[0], [1]]
      t = s |> drive_casting([{:modes, [0]}]) |> finish()
      assert {size(t, x), size(t, y), size(t, z)} == {{4, 2}, {4, 2}, {2, 2}}
      t = s |> drive_casting([{:modes, [1]}]) |> finish()
      assert [g, _] = tokens(t, a)
      assert Characteristics.colours(t, g) == [:R] and size(t, g.id) == {1, 1}
      assert Characteristics.subtypes(t, g) == [:goblin]
    end

    test "Improvised Club: an artifact or creature for 4 to anything; countered, it's gone still" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Improvised Club")
      s = lands(s, a, "Mountain", 2)
      refute about?(s, id)
      {split, s} = put(s, a, "Bonesplitter")
      s = cast_all(s, id, [player(b)])
      refute on_battlefield?(s, split)
      assert s |> finish() |> life(b) == 16
    end

    test "Hordeling Outburst makes three" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Hordeling Outburst")
      assert s |> lands(a, "Mountain", 3) |> cast(id) |> finish() |> tokens(a) |> length() == 3
    end

    test "Plasma Bolt: 2, or 3 once a nonland permanent has left, a token or a bounced one" do
      {s, a, b} = table()
      {[bears, forest], s} = put_all(s, b, ["Grizzly Bears", "Forest"])
      {id, s} = give(s, a, "Plasma Bolt")
      s = lands(s, a, "Mountain", 1)
      assert s |> cast(id, [{:player, b}]) |> finish() |> life(b) == 18
      land = s |> buried(forest)
      assert land |> cast(id, [{:player, b}]) |> finish() |> life(b) == 18

      for zone <- [:hand, :exile, :graveyard] do
        t = s |> buried(bears, zone) |> cast(id, [{:player, b}]) |> finish()
        assert life(t, b) == 17
      end

      # Counted as it resolves.
      assert s |> cast(id, [{:player, b}]) |> buried(bears) |> finish() |> life(b) == 17
    end

    test "Reckless Impulse and Wrenn's Resolve: until the end of your next turn" do
      for name <- ["Reckless Impulse", "Wrenn's Resolve"] do
        {s, a, _} = table()
        {_, s} = on_top(s, a, "Mountain")
        {_, s} = on_top(s, a, "Hordeling Outburst")
        {id, s} = give(s, a, name)
        s = s |> lands(a, "Mountain", 5) |> cast(id) |> finish()
        assert Enum.sort(exile(s, a)) == ["Hordeling Outburst", "Mountain"]
        assert length(castable(s, a)) == 1 and length(plays(s)) == 1
        two = pass_until(s, at(2, :main1))
        assert castable(two, a) == [] and plays(two) == []
        three = pass_until(s, at(3, :main1))
        assert length(castable(three, a)) == 1 and length(plays(three)) == 1
        cast = three |> act!(hd(castable(three, a))) |> pay() |> finish()
        assert length(tokens(cast, a)) == 3
        five = pass_until(s, at(5, :main1))
        assert castable(five, a) == [] and plays(five) == [] and length(exile(five, a)) == 2
      end
    end

    test "Seize Opportunity on the opponent's turn: until the end of your next; or +2/+1 on two" do
      {s, a, b} = table()
      {id, s} = give(s, a, "Seize Opportunity")
      {[x], s} = put_all(s, a, ["Grizzly Bears"])
      {y, s} = put(s, b, "Mother Bear")
      s = lands(s, a, "Mountain", 3)
      p = act!(s, {:cast, id})
      p = cast_steps(p, [{:modes, [1]}, permanent(x), permanent(y)]) |> finish()
      assert {size(p, x), size(p, y)} == {{4, 3}, {4, 3}}
      none = s |> act!({:cast, id}) |> cast_steps([{:modes, [1]}, permanent(x)]) |> finish()
      assert size(none, x) == {4, 3}

      s = s |> pass_until(&(&1.turn == 2 and &1.step == :main1 and &1.priority == a))
      {_, s} = on_top(s, a, "Quick Study")
      s = lands(s, a, "Island", 4)

      {id, s} =
        if "Seize Opportunity" in hand(s, a), do: {id, s}, else: give(s, a, "Seize Opportunity")

      s = s |> act!({:cast, id}) |> cast_steps([{:modes, [0]}]) |> finish()
      s = if s.priority == a, do: s, else: act!(s, :pass)
      assert length(exile(s, a)) == 2
      three = pass_until(s, at(3, :main2))
      assert length(castable(three, a)) == 1 and plays(three) != []
      four = pass_until(s, &(&1.turn == 4 and &1.step == :main1 and &1.priority == a))
      assert castable(four, a) == []
    end

    # Takes each of `wanted` once, in turn, whenever on offer; declines the rest.
    defp cast_steps(%{pending: nil} = s, _), do: s

    defp cast_steps(s, wanted) do
      d = decision(s)

      case Enum.find(wanted, &(&1 in d.options)) do
        nil ->
          stop =
            Enum.find([:done, {:target, nil}, {:target, :none}, :no_target], &(&1 in d.options))

          s |> act!(stop || hd(d.options)) |> cast_steps(wanted)

        w ->
          s |> act!(w) |> cast_steps(List.delete(wanted, w))
      end
    end
  end

  describe "white spells" do
    test "Thraben Charm: twice your creatures as it resolves; an enchantment; graveyards" do
      {s, a, b} = table()
      {[x, _], s} = put_all(s, a, ["Grizzly Bears", "Mother Bear"])
      {wurm, s} = put(s, b, "Bramble Wurm")
      {_, s} = put(s, b, "Tortured Existence")
      {_, s} = in_graveyard(s, a, "Doom Blade")
      {_, s} = in_graveyard(s, b, "Doom Blade")
      {id, s} = give(s, a, "Thraben Charm")
      s = s |> lands(a, "Plains", 2) |> act!({:cast, id})
      assert modes(s) == [[0], [1], [2]]
      dmg = cast_steps(s, [{:modes, [0]}, permanent(wurm)])
      assert dmg |> finish() |> damage(wurm) == 4
      assert dmg |> buried(x) |> finish() |> damage(wurm) == 2
      ench = s |> cast_steps([{:modes, [1]}]) |> finish()
      assert mine(ench, b, "Tortured Existence") == []
      both = s |> cast_steps([{:modes, [2]}, player(a), player(b)]) |> finish()
      assert graveyard(both, a) == ["Thraben Charm"] and graveyard(both, b) == []
      one = s |> cast_steps([{:modes, [2]}, player(b)]) |> finish()
      assert Enum.sort(graveyard(one, a)) == ["Doom Blade", "Thraben Charm"]
      assert graveyard(one, b) == []
    end

    test "Unbounded Potential: two counters, or proliferate; entwined, the new ones too" do
      {s, a, b} = table()
      {[x, y], s} = put_all(s, a, ["Grizzly Bears", "Mother Bear"])
      {z, s} = put(s, b, "Bramble Wurm", counters: %{m1m1: 1})
      {id, s} = give(s, a, "Unbounded Potential")
      s = lands(s, a, "Plains", 2)
      t = s |> act!({:cast, id})
      assert modes(t) == [[0], [1]]
      t = t |> cast_steps([{:modes, [0]}, permanent(x), permanent(y)]) |> finish()
      assert {size(t, x), size(t, y)} == {{3, 3}, {3, 3}}
      s = s |> lands(a, "Plains", 4) |> act!({:cast, id})
      assert Enum.any?(options(s), &(&1 in [:entwine, {:modes, [0, 1]}]))
      s = cast_steps(s, [:entwine, {:modes, [0, 1]}, permanent(x), permanent(y)])
      assert Enum.all?(mine(s, a, "Plains"), & &1.tapped)
      s = settle(s)
      s = s |> act!({:proliferate, {:permanent, x}}) |> act!({:proliferate, {:permanent, z}})
      s = s |> act!(:done) |> finish()
      assert {counters(s, x, :p1p1), counters(s, y, :p1p1), counters(s, z, :m1m1)} == {2, 1, 2}
    end

    test "Triplicate Spirits: convoked by sick creatures, white ones for {W}" do
      {s, a, _} = table()
      {[w1, w2], s} = put_all(s, a, ["Stormfront Pegasus", "Fortress Kin-Guard"])
      {_, s} = put(s, a, "Grizzly Bears", summoning_sick: true)
      {_, s} = put(s, a, "Grizzly Bears", tapped: true)
      {id, s} = give(s, a, "Triplicate Spirits")
      s = lands(s, a, "Island", 2)
      refute {:cast, id} in options(s)
      s = lands(s, a, "Island", 1)
      s = act!(s, {:cast, id})
      s = convoke(s)
      assert Enum.all?([w1, w2], &State.permanent(s, &1).tapped)
      s = finish(s)
      assert [t, _, _] = tokens(s, a)
      assert size(s, t.id) == {1, 1} and has?(s, t.id, :flying)
      assert Characteristics.colours(s, t) == [:W] and Characteristics.subtypes(s, t) == [:spirit]
    end

    defp convoke(%{pending: nil} = s), do: s
    defp convoke(s), do: s |> act!(hd(options(s))) |> convoke()

    test "Battle Screech: two white Birds, then again for three white creatures, then exiled" do
      {s, a, _} = table()
      {pegasus, s} = put(s, a, "Stormfront Pegasus", summoning_sick: true)
      {bears, s} = put(s, a, "Grizzly Bears")
      {id, s} = give(s, a, "Battle Screech")
      s = s |> lands(a, "Plains", 4) |> cast(id) |> finish()
      assert [_, _] = birds = tokens(s, a)

      assert Enum.all?(
               birds,
               &(Characteristics.colours(s, &1) == [:W] and has?(s, &1.id, :flying))
             )

      assert [option] = for({k, _} = o <- options(s), k == :flashback, do: o)
      s = act!(s, option)
      s = if s.pending, do: drive_casting(s, []), else: s
      assert State.permanent(s, pegasus).tapped and not State.permanent(s, bears).tapped
      s = finish(s)
      assert length(tokens(s, a)) == 4 and exile(s, a) == ["Battle Screech"]
      assert graveyard(s, a) == []
    end
  end

  describe "blue and green spells" do
    test "Quick Study, Serum Visions, Deep Analysis" do
      {s, a, b} = table()
      s = s |> no_hand(a) |> no_hand(b)
      {study, s} = give(s, a, "Quick Study")
      {visions, s} = give(s, a, "Serum Visions")
      {deep, s} = give(s, a, "Deep Analysis")
      s = s |> lands(a, "Island", 9)
      assert s |> cast(study) |> finish() |> hand(a) |> length() == 4
      v = s |> cast(visions) |> settle()
      assert decision(v).kind == :scry and length(hand(v, a)) == 3
      s = s |> cast(deep, [{:player, b}]) |> finish()
      assert length(hand(s, b)) == 2
      [option] = for {:flashback, _} = o <- options(s), do: o
      poor = State.update_player(s, a, &%{&1 | life: 2})
      refute option in options(poor)
      s = s |> act!(option) |> act!(player(a)) |> pay()
      assert life(s, a) == 17
      s = finish(s)
      assert length(hand(s, a)) == 4 and exile(s, a) == ["Deep Analysis"]
    end

    test "Vines of Vastwood: shields anyone's creature from your opponents; kicked +4/+4" do
      {s, a, b} = table()
      {x, s} = put(s, b, "Grizzly Bears")
      {vines, s} = give(s, a, "Vines of Vastwood")
      {vines2, s} = give(s, b, "Vines of Vastwood")
      {blade, s} = give(s, a, "Doom Blade")
      s = s |> lands(a, "Forest", 2) |> lands(a, "Swamp", 2) |> lands(b, "Forest", 1)
      # b's own spell on b's creature, answered: it fizzles.
      s = pass_until(s, at(1, :main1))
      s = s |> act!({:cast, vines}) |> cast_steps([:no_kick, permanent(x)]) |> finish()
      assert size(s, x) == {2, 2}
      theirs = act!(s, :pass)
      refute about?(theirs, vines2)
      s = act!(s, {:cast, blade})
      assert permanent(x) in options(s)
      {s, a, _} = table()
      {x, s} = put(s, a, "Grizzly Bears")
      {vines, s} = give(s, a, "Vines of Vastwood")
      s = s |> lands(a, "Forest", 2) |> act!({:cast, vines}) |> cast_steps([:kick, permanent(x)])
      assert Enum.all?(mine(s, a, "Forest"), & &1.tapped)
      assert s |> finish() |> size(x) == {6, 6}
    end
  end
end
