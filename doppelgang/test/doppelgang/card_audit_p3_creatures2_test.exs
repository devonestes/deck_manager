defmodule Doppelgang.CardAuditP3Creatures2Test do
  # The Pauper Cube's creatures (the rest), against their official rulings.
  use ExUnit.Case, async: true

  import Doppelgang.{CardAudit, Scenario, Table}

  alias Doppelgang.{Characteristics, State}

  defp exile(s, p), do: for(o <- State.player(s, p).exile, do: o.card.name)
  defp activations(s, id), do: for({:activate, ^id, i} <- options(s), do: i)
  defp count(s, id, kind, n), do: State.update_permanent(s, id, &%{&1 | counters: %{kind => n}})

  # The second player attacks with these on turn 2; the first is asked for blocks.
  defp attacked(s, ids) do
    s = pass_until(s, at(2, :declare_attackers))
    s = Enum.reduce(ids, s, &act!(&2, {:attack, &1})) |> act!(:done)
    pass_until(s, &((&1.pending != nil and decision(&1).kind == :block) or &1.step == :main2))
  end

  describe "Expanding Ooze" do
    test "adapts only without a +1/+1 counter; any counter, Equipment or your Aura modifies" do
      {s, a, b} = table()

      {[ooze, bears, stunned, equipped, theirs_on, plain], s} =
        put_all(s, a, ["Expanding Ooze"] ++ List.duplicate("Grizzly Bears", 5))

      {theirs, s} = put(s, b, "Grizzly Bears")
      {bola, s} = put(s, b, "Leonin Bola")
      s = State.set_attached(s, bola, equipped)
      {aura, s} = put(s, a, "Clawing Torment")
      s = State.set_attached(s, aura, bears)
      {aura, s} = put(s, b, "Pillory of the Sleepless")
      s = State.set_attached(s, aura, theirs_on)
      s = s |> count(stunned, :stun, 1) |> count(theirs, :p1p1, 1)
      s = s |> lands(a, "Swamp", 2) |> lands(a, "Forest", 2)
      s = s |> activate(ooze, 0) |> both_pass()
      assert size(s, ooze) == {4, 4}
      # It can always be activated, for nothing.
      s = s |> activate(ooze, 0) |> both_pass()
      assert size(s, ooze) == {4, 4}
      s = play_until(s, at(3, :declare_attackers))
      s = s |> act!({:attack, ooze}) |> act!(:done)
      ids = Enum.sort(for {:target, {:permanent, id}} <- options(s), do: id)
      assert ids == Enum.sort([ooze, bears, stunned, equipped])
      refute plain in ids or theirs in ids
      s = s |> act!(permanent(equipped)) |> both_pass()
      assert size(s, equipped) == {3, 3}
    end
  end

  test "Furnace Strider: two oil counters, haste for one of yours, itself at once" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Furnace Strider")
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = s |> lands(a, "Mountain", 5) |> cast(id) |> resolve()
    [%{id: id}] = mine(s, a, "Furnace Strider")
    assert counters(s, id, :oil) == 2
    s = act!(s, {:activate, id, 0})
    refute s.pending != nil and about?(s, theirs)
    s = if s.pending, do: act!(s, permanent(id)), else: s
    s = both_pass(s)
    assert counters(s, id, :oil) == 1 and has?(s, id, :haste)
    s = pass_until(s, at(1, :declare_attackers))
    assert {:attack, id} in options(s)
    s = s |> count(id, :oil, 0) |> pass_until(at(1, :main2))
    assert activations(s, id) == []
  end

  describe "Alabaster Host Intercessor" do
    test "until it leaves; already gone, nothing; plainscycling finds any Plains" do
      {s, a, b} = table()
      {angel, s} = put(s, b, "Serra Angel")
      {id, s} = give(s, a, "Alabaster Host Intercessor")
      {other, s} = give(s, a, "Alabaster Host Intercessor")
      s = s |> lands(a, "Plains", 8) |> cast(id) |> both_pass()
      s = if s.pending, do: act!(s, permanent(angel)), else: s
      [%{id: host}] = mine(s, a, "Alabaster Host Intercessor")
      gone = s |> buried(host) |> both_pass()
      assert on_battlefield?(gone, angel)
      s = both_pass(s)
      assert exile(s, b) == ["Serra Angel"]
      back = s |> buried(host) |> act!(:pass)
      assert [_] = mine(back, b, "Serra Angel")

      {_, s} = on_top(s, a, "Deserted Beach")
      {_, s} = on_top(s, a, "Festering Thicket")
      s = s |> act!({:activate_in_hand, other, 0}) |> pay() |> both_pass()
      assert decision(s).kind == :search
      assert Enum.uniq(offered(s)) == ["Plains"]
      n = length(hand(s, a))
      assert s |> act!(:fail_to_find) |> hand(a) |> length() == n
      assert s |> pick("Plains") |> hand(a) |> length() == n + 1
    end
  end

  test "Voracious Vermin: a Rat that can't block; others of yours dying, tokens too" do
    {s, a, b} = table()
    {id, s} = give(s, a, "Voracious Vermin")
    s = s |> lands(a, "Swamp", 3) |> cast(id) |> resolve()
    [%{id: id}] = mine(s, a, "Voracious Vermin")
    [rat] = mine(s, a, "Rat")
    assert has?(s, rat.id, :cant_block) and Characteristics.colours(s, rat) == [:B]
    {theirs, s} = put(s, b, "Grizzly Bears")
    s = s |> buried(theirs) |> act!(:pass) |> resolve()
    assert counters(s, id, :p1p1) == 0
    s = s |> buried(rat.id) |> act!(:pass) |> resolve()
    assert counters(s, id, :p1p1) == 1
  end

  describe "Blood Aspirant" do
    test "its counter before the ability; the target can't block; enchantments do" do
      {s, a, b} = table()
      {[blood, ring], s} = put_all(s, a, ["Blood Aspirant", "Weakstone's Subjugation"])
      s = State.set_attached(s, ring, blood)
      {angel, s} = put(s, b, "Serra Angel")
      {_, s} = put(s, a, "Leonin Bola")
      s = lands(s, a, "Mountain", 2)
      s = act!(s, {:activate, blood, 0}) |> act!(permanent(angel))
      s = play_until(s, &(&1.pending == nil or decision(&1).kind == :sacrifice))
      s = if s.pending, do: act!(s, {:sacrifice, ring}), else: s
      s = play_until(s, &(&1.pending == nil))
      assert length(s.stack) == 2
      s = both_pass(s)
      assert size(s, blood) == {2, 2} and damage(s, angel) == 0
      s = both_pass(s)
      assert damage(s, angel) == 1 and has?(s, angel, :cant_block)
      refute s |> pass_until(at(2, :main1)) |> has?(angel, :cant_block)
    end

    test "itself as the cost; not a noncreature artifact" do
      {s, a, b} = table()
      {[blood, _], s} = put_all(s, a, ["Blood Aspirant", "Leonin Bola"])
      {bears, s} = put(s, b, "Grizzly Bears")
      s = s |> lands(a, "Mountain", 2) |> act!({:activate, blood, 0}) |> act!(permanent(bears))
      s = play_until(s, &(&1.pending == nil))
      assert graveyard(s, a) == ["Blood Aspirant"]
      s = resolve(s)
      assert damage(s, bears) == 1
    end
  end

  test "Thunderhead Gunner: once each turn, as a sorcery" do
    {s, a, _} = table()
    {gunner, s} = put(s, a, "Thunderhead Gunner")
    n = length(hand(s, a))
    s = s |> act!({:activate, gunner, 0})
    s = play_until(s, &(&1.pending == nil))
    assert length(hand(s, a)) == n - 1 and length(s.stack) == 1
    s = both_pass(s)
    assert length(hand(s, a)) == n
    assert activations(s, gunner) == []
    s = pass_until(s, at(2, :main1)) |> act!(:pass)
    assert activations(s, gunner) == []
    s = pass_until(s, at(3, :main1))
    assert activations(s, gunner) == [0]
  end

  test "Soltari Trooper: shadow both ways, +1/+1 attacking" do
    {s, a, b} = table()
    {[trooper, own], s} = put_all(s, a, ["Soltari Trooper", "Soltari Trooper"])
    {theirs, s} = put(s, b, "Grizzly Bears")
    {shade, s} = put(s, b, "Soltari Trooper")
    t = s |> to_attacks() |> attack([trooper])
    assert size(t, trooper) == {2, 2}
    assert options(t) == [{:block, shade, trooper}, :done]
    s = attacked(s, [theirs])
    refute s.pending != nil and Enum.any?(options(s), &match?({:block, ^own, _}, &1))
  end

  describe "Guardian of the Guildpact" do
    test "protected from one colour; not from two, nor from none" do
      {s, a, b} = table()
      {g, s} = put(s, a, "Guardian of the Guildpact")

      {[mono, two, none], s} =
        put_all(s, b, ["Grizzly Bears", "Expanding Ooze", "Filigree Familiar"])

      # Hybrid mana: two colours.
      {hybrid, s} = put(s, b, "Judge's Familiar")
      {[growth, bola], s} = Enum.map_reduce(["Giant Growth", "Capsize"], s, &give(&2, a, &1))
      s = s |> lands(a, "Forest", 1) |> lands(a, "Island", 3)
      refute s |> act!({:cast, growth}) |> about?(g)
      refute s |> act!({:cast, bola}) |> about?(g)
      {pillory, s} = give(s, a, "Pillory of the Sleepless")
      t = s |> lands(a, "Plains", 2) |> lands(a, "Swamp", 1)
      assert t |> act!({:cast, pillory}) |> about?(g)
      s = attacked(s, [mono, two, none, hybrid])
      s = Enum.reduce([mono], s, &act!(&2, {:block, g, &1})) |> act!(:done)
      s = pass_until(s, &(&1.step == :main2))
      assert on_battlefield?(s, g) and damage(s, g) == 0
    end

    test "monocoloured creatures can't block it, others can; an Aura of one colour falls off" do
      {s, a, b} = table()
      {g, s} = put(s, a, "Guardian of the Guildpact")

      {[mono, two, none], s} =
        put_all(s, b, ["Grizzly Bears", "Expanding Ooze", "Filigree Familiar"])

      t = s |> to_attacks() |> attack([g])
      assert {:block, two, g} in options(t) and {:block, none, g} in options(t)
      refute {:block, mono, g} in options(t)
      {aura, s} = put(s, b, "Clawing Torment")
      {gold, s} = put(s, b, "Pillory of the Sleepless")
      s = s |> State.set_attached(aura, g) |> State.set_attached(gold, g) |> act!(:pass)
      refute on_battlefield?(s, aura)
      assert on_battlefield?(s, gold)
    end
  end

  describe "Guildsworn Prowler" do
    test "a card dying attacking or in peace, not blocking" do
      {s, a, b} = table()
      {[prowler, other], s} = put_all(s, a, ["Guildsworn Prowler", "Guildsworn Prowler"])
      {bears, s} = put(s, b, "Grizzly Bears")
      quiet = s |> buried(prowler) |> act!(:pass)
      assert length(quiet.stack) == 1
      s = attacked(s, [bears])
      s = s |> act!({:block, prowler, bears}) |> act!(:done)
      # The other isn't blocking.
      assert s |> buried(other) |> act!(:pass) |> Map.get(:stack) |> length() == 1
      n = length(hand(s, a))
      s = pass_until(s, &(&1.step == :main2 or &1.stack != []))
      assert s.stack == [] and length(hand(s, a)) == n
      refute on_battlefield?(s, prowler) or on_battlefield?(s, bears)
    end
  end

  test "Falkenrath Noble: itself and each other creature dying at once, whoever's" do
    {s, a, b} = table()
    {_, s} = put_all(s, a, ["Falkenrath Noble", "Grizzly Bears"])
    {_, s} = put(s, b, "Grizzly Bears")
    {rats, s} = put(s, a, "Crypt Rats")
    s = s |> lands(a, "Swamp", 2)
    s = s |> act!({:activate, rats, 0}) |> act!({:x, 2}) |> pay() |> both_pass()

    s =
      play_until(s, &(&1.pending == nil and &1.stack == []), fn d ->
        Enum.find(d.options, hd(d.options), &(&1 == player(b)))
      end)

    # Four creatures: 2 damage and 4 drains.
    assert {life(s, a), life(s, b)} == {22, 14}
  end

  describe "Starbreach Whale" do
    test "warp: exiled at the end step, cast again from exile on a later turn" do
      {s, a, _} = table()
      {id, s} = give(s, a, "Starbreach Whale")
      s = s |> lands(a, "Island", 5) |> cast_with(id, :warp) |> both_pass() |> both_pass()
      assert decision(s).kind == :surveil
      s = finish(s)
      s = pass_until(s, at(2, :upkeep))
      assert exile(s, a) == ["Starbreach Whale"]
      s = pass_until(s, at(3, :main1))
      [card] = State.player(s, a).exile
      s = lands(s, a, "Island", 5)
      option = Enum.find(options(s), &(is_tuple(&1) and elem(&1, 1) == card.id))
      assert option
      s = s |> act!(option) |> pay() |> finish()
      s = pass_until(s, at(4, :main1))
      assert [_] = mine(s, a, "Starbreach Whale")
    end
  end

  test "Carrion Feeder: any creature, itself too; can't block" do
    {s, a, b} = table()
    {[feeder, bears], s} = put_all(s, a, ["Carrion Feeder", "Grizzly Bears"])
    {theirs, s} = put(s, b, "Grizzly Bears")
    s1 = act!(s, {:activate, feeder, 0})
    assert offered(s1) == ["Carrion Feeder", "Grizzly Bears"]
    s1 = s1 |> act!({:sacrifice, bears}) |> both_pass()
    assert size(s1, feeder) == {2, 2}
    t = attacked(s, [theirs])
    refute Enum.any?(options(t), &match?({:block, ^feeder, _}, &1))
  end

  describe "Gray Merchant" do
    test "devotion as it resolves, hybrid symbols and Auras on theirs, itself if there" do
      {s, a, b} = table()
      {bears, s} = put(s, b, "Grizzly Bears")
      {aura, s} = put(s, a, "Clawing Torment")
      s = State.set_attached(s, aura, bears)
      {f, s} = put(s, a, "Ferocity of the Hunt")
      s = State.set_attached(s, f, bears)
      {_, s} = put(s, b, "Gray Merchant of Asphodel")
      {id, s} = give(s, a, "Gray Merchant of Asphodel")
      s = s |> lands(a, "Swamp", 5) |> cast(id) |> both_pass()
      t = both_pass(s)
      assert {life(t, a), life(t, b)} == {24, 16}
      [%{id: gary}] = mine(s, a, "Gray Merchant of Asphodel")
      t = s |> buried(gary) |> both_pass()
      assert {life(t, a), life(t, b)} == {22, 18}
    end
  end

  test "Putrid Leech: 2 life, once a turn, not with 1 life" do
    {s, a, _} = table()
    {leech, s} = put(s, a, "Putrid Leech")
    s = s |> activate(leech, 0) |> both_pass()
    assert life(s, a) == 18 and size(s, leech) == {4, 4}
    assert activations(s, leech) == []
    s = pass_until(s, at(2, :main1)) |> act!(:pass)
    assert size(s, leech) == {2, 2} and activations(s, leech) == [0]
    s = State.update_player(s, a, &%{&1 | life: 1})
    assert activations(s, leech) == []
  end
end
