defmodule Doppelgang.VintageAuditR2CastingTest do
  @moduledoc "Vintage Cube cards checked against their rulings: alternative, additional and kicked costs."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.CardsInZones

  alias Doppelgang.{Characteristics, MadeUp, State}

  @bear "Test Bear {1}{G}\nCreature — Bear 2/2"

  setup do
    {s, p, q} = start()
    s = main(s)

    s =
      s |> State.update_player(p, &%{&1 | hand: []}) |> State.update_player(q, &%{&1 | hand: []})

    %{s: s, p: p, q: q}
  end

  defp exiled(s, p), do: names(s, p, :exile)
  defp top(s), do: {:spell, hd(s.stack).id}
  defp size(s, id), do: Characteristics.power_toughness(s, State.permanent(s, id))
  defp ways(s, id), do: for({:cast_with, ^id, way} <- options(s), do: way)
  defp casts(s, id), do: for({:cast, ^id} = o <- options(s), do: o)

  # The opponent `q` holding priority with `p`'s spell on the stack.
  defp opposing(s, p, name) do
    {id, s} = give(s, p, name)
    {s |> cast(id) |> act!(:pass), hd(s.stack |> List.wrap() |> Enum.take(1) |> Kernel.++([nil]))}
  end

  describe "Force of Negation" do
    test "exiles the spell it counters, and can't exile itself or a card of another colour",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Swamp", 1)
      {force, s} = give(s, q, "Force of Negation")
      {_, s} = give(s, q, "Lightning Bolt")
      {s, _} = opposing(s, p, "Dark Ritual")
      assert ways(s, force) == []
      {pitched, s} = give(s, q, "Force of Negation")
      {_, s} = give(s, q, "Omnath, Locus of Creation")
      s = act!(s, {:cast_with, force, :alternative})
      s = act!(s, {:target, {:spell, Enum.find(s.stack, &(&1.card.name == "Dark Ritual")).id}})
      # Omnath is blue too; the bolt isn't, nor may it be paid with itself.
      assert length(options(s)) == 2 and {:exile, pitched} in options(s)
      s = s |> act!({:exile, pitched}) |> finish()
      assert exiled(s, p) == ["Dark Ritual"]
      assert graveyard(s, p) == []
      assert graveyard(s, q) == ["Force of Negation"]
      assert exiled(s, q) == ["Force of Negation"]
    end

    test "can't target a creature spell, nor be free on its owner's turn", %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Bayou")
      {elf, s} = give(s, p, "Llanowar Elves")
      {force, s} = give(s, q, "Force of Negation")
      {_, s} = give(s, q, "Brainstorm")
      s = s |> cast(elf) |> act!(:pass)
      assert ways(s, force) == []

      {_, s} = put(s, p, "Bayou")
      s = act!(s, :pass)
      {mine, s} = give(s, p, "Force of Negation")
      {_, s} = give(s, p, "Brainstorm")
      {ritual, s} = give(s, p, "Dark Ritual")
      s = cast(s, ritual)
      assert ways(s, mine) == []
    end
  end

  describe "Force of Will" do
    test "can be paid with the last point of life, and taxed", %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Swamp")
      {force, s} = give(s, q, "Force of Will")
      {blue, s} = give(s, q, "Brainstorm")
      s = State.update_player(s, q, &%{&1 | life: 1})
      {s, _} = opposing(s, p, "Dark Ritual")

      s =
        s
        |> act!({:cast_with, force, :alternative})
        |> act!({:target, {:spell, spell(s, "Dark Ritual")}})

      s = act!(s, {:exile, blue})
      assert s.result != nil or life(s, q) == 0
    end

    test "an ordinary cast costs {3}{U}{U} and no life", %{s: s, p: p, q: q} do
      s = s |> lands(p, "Swamp", 1) |> lands(q, "Island", 5)
      {force, s} = give(s, q, "Force of Will")
      {s, _} = opposing(s, p, "Dark Ritual")
      assert ways(s, force) == []
      s = s |> cast(force, [{:spell, spell(s, "Dark Ritual")}]) |> finish()
      assert life(s, q) == 20
      assert graveyard(s, p) == ["Dark Ritual"]
    end
  end

  defp spell(s, name), do: Enum.find(s.stack, &(&1.card.name == name)).id

  describe "Force of Vigor" do
    test "two different targets, one or none", %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Swamp")
      {crypt, s} = put(s, p, "Mana Crypt")
      {bond, s} = put(s, p, "Fastbond")
      {bear, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
      {force, s} = give(s, q, "Force of Vigor")
      {green, s} = give(s, q, "Llanowar Elves")
      s = act!(s, :pass)
      s = act!(s, {:cast_with, force, :alternative})
      refute {:target, {:permanent, bear}} in options(s)
      s = act!(s, {:target, {:permanent, crypt}})
      refute {:target, {:permanent, crypt}} in options(s)
      one = s |> act!(:no_target) |> act!({:exile, green}) |> finish()
      assert on_battlefield?(one, bond) and not on_battlefield?(one, crypt)
      two = s |> act!({:target, {:permanent, bond}}) |> act!({:exile, green}) |> finish()
      refute on_battlefield?(two, bond) or on_battlefield?(two, crypt)
    end
  end

  test "Gush and Daze return tapped Islands of any kind; Daze's victim may pay",
       %{s: s, p: p, q: q} do
    s = lands(s, p, "Swamp", 2)
    {sea, s} = put(s, q, "Underground Sea", tapped: true)
    {_, s} = put(s, q, "Swamp")
    {daze, s} = give(s, q, "Daze")
    {gush, s} = give(s, q, "Gush")
    {ritual, s} = give(s, p, "Dark Ritual")
    s = s |> cast(ritual) |> act!(:pass)
    assert ways(s, gush) == []
    s = s |> act!({:cast_with, daze, :alternative}) |> act!({:target, top(s)})
    assert options(s) == [{:return, sea}]
    s = act!(s, {:return, sea})
    assert Enum.sort(names(s, q, :hand)) == ["Gush", "Underground Sea"]
    s = s |> act!(:pass) |> act!(:pass)
    # The ritual's controller is asked for {1}.
    assert %{player: ^p} = decision(s)
    countered = finish(s, &List.last(&1.options))
    assert "Dark Ritual" in graveyard(countered, p)
  end

  test "Mine Collapse isn't free on another's turn, and can't hit a player or be paid for with an opponent's Mountain",
       %{s: s, p: p, q: q} do
    {_, s} = put(s, q, "Mountain")
    {bear, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
    {theirs, s} = give(s, q, "Mine Collapse")
    {mine, s} = give(s, p, "Mine Collapse")
    assert ways(s, mine) == []
    {plateau, s} = put(s, p, "Plateau")
    assert ways(s, mine) == [:alternative]
    t = act!(s, {:cast_with, mine, :alternative})
    assert options(t) == [{:target, {:permanent, bear}}]
    t = act!(t, {:target, {:permanent, bear}})
    assert options(t) == [{:sacrifice, plateau}]
    assert ways(act!(s, :pass), theirs) == []
  end

  describe "Once Upon a Time" do
    test "a creature or a land, or nothing; the rest go under", %{s: s, p: p} do
      {_, s} =
        library(s, p, [
          "Dark Ritual",
          "Forest",
          "Llanowar Elves",
          "Brainstorm",
          "Mana Crypt",
          "Swamp"
        ])

      {once, s} = give(s, p, "Once Upon a Time")
      s = act!(s, {:cast_with, once, :alternative})
      s = s |> act!(:pass) |> act!(:pass)
      assert length(options(s)) == 3
      t = s |> act!(List.last(options(s))) |> finish()
      assert length(names(t, p, :hand)) == 1
      assert hd(names(t, p, :hand)) in ["Forest", "Llanowar Elves"]
      assert hd(names(t, p, :library)) == "Swamp" and count(t, p, :library) == 5
    end

    test "counts a spell that was countered or cast by its owner only", %{s: s, p: p, q: q} do
      s = s |> lands(p, "Swamp", 1) |> lands(q, "Swamp", 1)
      {once, s} = give(s, q, "Once Upon a Time")
      {ritual, s} = give(s, p, "Dark Ritual")
      {theirs, s} = give(s, q, "Dark Ritual")
      s = s |> cast(ritual) |> act!(:pass)
      # Only the opponent has cast a spell.
      assert ways(s, once) == [:alternative]
      s = s |> cast(theirs)
      assert ways(s, once) == []
    end
  end

  describe "pay X life" do
    test "Toxic Deluge flashed back still asks for X life; not creatures that come later",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Swamp", 4)
      {_, s} = put(s, p, "Mountain")
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {deluge, s} = in_graveyard(s, p, "Toxic Deluge")
      {flash, s} = give(s, p, "Flashback")
      s = s |> cast(flash, [{:card, deluge}]) |> finish()
      s = act!(s, {:flashback, deluge})
      s = s |> act!({:x, 1}) |> pay() |> finish()
      assert life(s, p) == 19
      assert size(s, bear) == {1, 1}
      assert exiled(s, p) == ["Toxic Deluge"]
      {late, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      assert size(s, late) == {2, 2}
      s = pass_until(s, at(2, :main1))
      assert size(s, bear) == {2, 2}
    end

    test "Fire Covenant: with X 0 no targets, else at least 1 to each and only creatures",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Badlands", 3)
      {a, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {b, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {c, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
      {covenant, s} = give(s, p, "Fire Covenant")
      s = act!(s, {:cast, covenant})
      zero = act!(s, {:x, 0})
      assert decision(zero).kind == :pay
      two = s |> act!({:x, 2}) |> act!({:target, {:permanent, a}})
      refute {:target, {:player, q}} in options(two)
      two = act!(two, {:target, {:permanent, c}})
      # No third target for 2 damage, and 1 each is all there is.
      refute decision(two).kind == :target
      two = finish(two)
      assert Enum.all?([a, b, c], &on_battlefield?(two, &1))
      assert State.permanent(two, a).damage == 1 and State.permanent(two, c).damage == 1
    end

    test "Fire Covenant's damage isn't divided again when a target is gone", %{s: s, p: p, q: q} do
      s = s |> lands(p, "Badlands", 3) |> lands(q, "Island", 1)
      {a, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))

      {b, s} =
        MadeUp.into(s, q, :battlefield, MadeUp.card("Test Wall {1}{G}\nCreature — Wall 0/9"))

      {covenant, s} = give(s, p, "Fire Covenant")
      s = s |> act!({:cast, covenant}) |> act!({:x, 5})
      s = s |> act!({:target, {:permanent, a}}) |> act!({:target, {:permanent, b}}) |> act!(:done)
      s = s |> act!({:divide, 3}) |> pay()
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == a))}
      s = finish(s)
      assert State.permanent(s, b).damage == 2
    end

    test "Vicious Rivalry: X is 0 in the mana value of what's on the battlefield; lands and enchantments stay",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Bayou", 4)

      {hydra, s} =
        MadeUp.into(s, q, :battlefield, MadeUp.card("Test Hydra {X}{G}\nCreature — Hydra 3/3"))

      {bond, s} = put(s, q, "Fastbond")
      {relic, s} = put(s, q, "Coalition Relic")
      {rivalry, s} = give(s, p, "Vicious Rivalry")
      s = s |> act!({:cast, rivalry}) |> act!({:x, 1}) |> pay() |> finish()
      refute on_battlefield?(s, hydra)
      assert on_battlefield?(s, bond) and on_battlefield?(s, relic)
      assert length(mine(s, p, "Bayou")) == 4
    end
  end

  describe "Bitter Triumph" do
    test "discard or 3 life, whichever can be paid", %{s: s, p: p, q: q} do
      s = lands(s, p, "Swamp", 2)
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {walker, s} = put(s, q, "Teferi, Time Raveler", counters: %{loyalty: 4})
      {triumph, s} = give(s, p, "Bitter Triumph")
      only_life = act!(s, {:cast, triumph})
      assert length(options(only_life)) == 1
      poor = State.update_player(s, p, &%{&1 | life: 2})
      assert casts(poor, triumph) == []
      {card, poor} = give(poor, p, "Forest")
      t = act!(poor, {:cast, triumph})
      assert length(options(t)) == 1
      t = t |> act!(hd(options(t))) |> act!({:target, {:permanent, walker}})
      t = t |> act!({:discard, card}) |> pay() |> finish()
      refute on_battlefield?(t, walker)
      assert life(t, p) == 2
      t = only_life |> act!(hd(options(only_life))) |> act!({:target, {:permanent, bear}})
      t = t |> pay() |> finish()
      assert life(t, p) == 17
      refute on_battlefield?(t, bear)
    end
  end

  describe "kicked" do
    test "Thieving Skydiver may take its controller's own artifact; the theft outlasts it",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Island", 5)
      {crypt, s} = put(s, q, "Mana Crypt")
      {relic, s} = put(s, q, "Coalition Relic")
      {own, s} = put(s, p, "Pentad Prism")
      {diver, s} = give(s, p, "Thieving Skydiver")
      s = s |> act!({:cast, diver}) |> act!(:kick)
      assert {:x, 0} not in options(s) and {:x, 3} in options(s) and {:x, 4} not in options(s)
      s = s |> act!({:x, 2}) |> pay() |> act!(:pass) |> act!(:pass)

      assert Enum.sort(options(s)) ==
               Enum.sort(for(id <- [crypt, own], do: {:target, {:permanent, id}}))

      s = s |> act!({:target, {:permanent, crypt}}) |> finish()
      assert State.permanent(s, crypt).controller == p
      assert State.permanent(s, relic).controller == q
      [thief] = mine(s, p, "Thieving Skydiver")
      {_, s} = State.leave_battlefield(s, thief, :graveyard)
      s = pass_until(s, at(2, :main1))
      assert State.permanent(s, crypt).controller == p
    end

    test "not kicked it takes nothing", %{s: s, p: p, q: q} do
      s = lands(s, p, "Island", 5)
      {crypt, s} = put(s, q, "Mana Crypt")
      {diver, s} = give(s, p, "Thieving Skydiver")
      s = s |> act!({:cast, diver}) |> act!(:no_kick) |> pay() |> finish()
      assert State.permanent(s, crypt).controller == q
    end

    test "Batroc: his power as he is then, to different targets of any kind", %{s: s, p: p, q: q} do
      s = lands(s, p, "Mountain", 6)
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {walker, s} = put(s, q, "Teferi, Time Raveler", counters: %{loyalty: 5})
      {batroc, s} = give(s, p, "Batroc the Leaper")

      s =
        s
        |> act!({:cast, batroc})
        |> act!({:multikicker, 2})
        |> pay()
        |> act!(:pass)
        |> act!(:pass)

      s = act!(s, {:target, {:player, q}})
      refute {:target, {:player, q}} in options(s)
      s = act!(s, {:target, {:permanent, walker}})
      s = finish(s)
      [b] = mine(s, p, "Batroc the Leaper")
      assert size(s, b.id) == {4, 4}
      assert life(s, q) == 16
      assert State.permanent(s, walker).counters == %{loyalty: 1}
      assert on_battlefield?(s, bear)
    end

    test "Everflowing Chalice put onto the battlefield isn't kicked", %{s: s, p: p} do
      s = lands(s, p, "Library of Alexandria", 4)
      {chalice, s} = give(s, p, "Everflowing Chalice")
      s = act!(s, {:cast, chalice})
      assert {:multikicker, 2} in options(s) and {:multikicker, 3} not in options(s)
      s = s |> act!({:multikicker, 2}) |> pay() |> finish()
      [c] = mine(s, p, "Everflowing Chalice")
      assert c.counters == %{charge: 2}
      s = act!(s, {:activate, c.id, 0})
      assert State.player(s, p).mana == %{C: 2}
    end
  end

  describe "colours spent" do
    test "Prismatic Ending: any nonland target, X as high as liked, checked on resolution",
         %{s: s, p: p, q: q} do
      s = Enum.reduce(["Plains", "Island", "Swamp"], s, &lands(&2, p, &1, 1))
      {relic, s} = put(s, q, "Coalition Relic")
      {forest, s} = put(s, q, "Forest")
      {walker, s} = put(s, q, "Nissa, Who Shakes the World", counters: %{loyalty: 5})
      {ending, s} = give(s, p, "Prismatic Ending")
      s = act!(s, {:cast, ending})
      assert for({:x, n} <- options(s), do: n) |> Enum.sort() == [0, 1, 2]
      t = act!(s, {:x, 2})
      assert {:target, {:permanent, walker}} in options(t)
      refute {:target, {:permanent, forest}} in options(t)
      hit = t |> act!({:target, {:permanent, relic}}) |> pay() |> finish()
      assert exiled(hit, q) == ["Coalition Relic"]
      miss = t |> act!({:target, {:permanent, walker}}) |> pay() |> finish()
      assert on_battlefield?(miss, walker)
      short = s |> act!({:x, 1}) |> act!({:target, {:permanent, relic}}) |> pay() |> finish()
      assert on_battlefield?(short, relic)
    end

    test "colourless mana is no colour; two of one colour are one", %{s: s, p: p, q: q} do
      s = s |> lands(p, "Plains", 2) |> lands(p, "Library of Alexandria", 1)
      {prism, s} = put(s, q, "Pentad Prism")
      {ending, s} = give(s, p, "Prismatic Ending")
      s = s |> act!({:cast, ending}) |> act!({:x, 2}) |> act!({:target, {:permanent, prism}})
      s = s |> pay() |> finish()
      assert on_battlefield?(s, prism)
    end

    test "Pentad Prism not cast, or cast with one colour", %{s: s, p: p} do
      s = s |> lands(p, "Plains", 1) |> lands(p, "Library of Alexandria", 1)
      {prism, s} = give(s, p, "Pentad Prism")
      s = s |> cast(prism) |> finish()
      [o] = mine(s, p, "Pentad Prism")
      assert o.counters == %{charge: 1}
      s = act!(s, {:activate, o.id, 3})
      assert State.player(s, p).mana == %{R: 1}
      assert on_battlefield?(s, o.id)
      refute Enum.any?(options(s), &match?({:activate, _, _}, &1))
    end
  end

  test "Leyline Binding: the domain of two-type lands, nothing off {W}; what it took comes back",
       %{s: s, p: p, q: q} do
    s = Enum.reduce(["Tundra", "Badlands", "Taiga"], s, &lands(&2, p, &1, 1))
    {crypt, s} = put(s, q, "Mana Crypt")
    {land, s} = put(s, q, "Forest")
    {binding, s} = give(s, p, "Leyline Binding")
    s = s |> act!({:cast, binding})
    # Plains, Island, Swamp, Mountain, Forest: {W} is left.
    assert decision(s).context.cost == [:W]
    s = s |> pay() |> act!(:pass) |> act!(:pass)
    refute {:target, {:permanent, land}} in options(s)
    s = finish(s)
    refute on_battlefield?(s, crypt)
    [b] = mine(s, p, "Leyline Binding")
    {_, s} = State.leave_battlefield(s, b, :hand)
    assert [_] = mine(finish(act!(s, :pass)), q, "Mana Crypt")
  end

  test "Leyline Binding gone before its ability resolves takes nothing", %{s: s, p: p, q: q} do
    s = s |> lands(p, "Plains", 6)
    {crypt, s} = put(s, q, "Mana Crypt")
    {binding, s} = give(s, p, "Leyline Binding")
    s = s |> cast(binding) |> act!(:pass) |> act!(:pass)
    s = if s.pending, do: act!(s, {:target, {:permanent, crypt}}), else: s
    [b] = mine(s, p, "Leyline Binding")
    {_, s} = State.leave_battlefield(s, b, :graveyard)
    s = finish(s)
    assert on_battlefield?(s, crypt)
  end

  describe "Pest Infestation" do
    test "fewer targets than X still makes twice X; a target gone makes none", %{s: s, p: p, q: q} do
      s = lands(s, p, "Forest", 5)
      {crypt, s} = put(s, q, "Mana Crypt")
      {pest, s} = give(s, p, "Pest Infestation")
      s = act!(s, {:cast, pest})
      assert for({:x, n} <- options(s), do: n) == [2, 1, 0]
      s = act!(s, {:x, 2})
      none = s |> act!(:no_target) |> finish_casting() |> finish()
      assert length(mine(none, p, "Pest")) == 4
      assert on_battlefield?(none, crypt)
      one = s |> act!({:target, {:permanent, crypt}}) |> finish_casting()
      gone = %{one | battlefield: Enum.reject(one.battlefield, &(&1.id == crypt))} |> finish()
      assert mine(gone, p, "Pest") == []
      [token | _] = mine(none, p, "Pest")
      assert Characteristics.colours(none, token) |> Enum.sort() == [:B, :G]
      {_, t} = State.leave_battlefield(none, token, :graveyard)
      assert life(t |> act!(:pass) |> finish(), p) == 21
    end
  end

  defp finish_casting(s) do
    case decision(s).kind do
      :target -> s |> act!(:no_target) |> finish_casting()
      :pay -> pay(s)
      _ -> s
    end
  end

  describe "Abhorrent Oculus" do
    test "six cards even with another cost; five aren't enough", %{s: s, p: p} do
      s = lands(s, p, "Island", 3)
      {eye, s} = give(s, p, "Abhorrent Oculus")
      s = Enum.reduce(1..5, s, fn _, s -> s |> in_graveyard(p, "Forest") |> elem(1) end)
      assert casts(s, eye) == []
      {_, s} = in_graveyard(s, p, "Brainstorm")
      s = s |> act!({:cast, eye}) |> finish_exile() |> pay() |> finish()
      assert count(s, p, :exile) == 6
      assert [_] = mine(s, p, "Abhorrent Oculus")
      # Not in its controller's upkeep, in each opponent's.
      s = pass_until(s, &(&1.turn == 2 and &1.stack != []))
      assert s.step == :upkeep
      s = finish(s)
      assert Enum.count(s.battlefield, &(&1.controller == p and &1.card.face_down)) == 1
      assert count(s, p, :graveyard) == 1
      s = s |> pass_until(at(3, :main1)) |> finish()
      assert Enum.count(s.battlefield, &(&1.controller == p and &1.card.face_down)) == 1
    end
  end

  test "manifest dread with one card, with none; only a creature card turns face up, for its cost",
       %{s: s, p: p} do
    {_, s} = put(s, p, "Abhorrent Oculus")

    dread = fn s ->
      s |> pass_until(&(&1.turn == 2 and &1.step == :upkeep and &1.stack != [])) |> finish()
    end

    down = fn s -> Enum.filter(s.battlefield, & &1.card.face_down) end

    {_, one} = library(s, p, ["Dark Ritual"])
    one = dread.(one)
    assert [o] = down.(one)
    assert size(one, o.id) == {2, 2} and Characteristics.colours(one, o) == []
    assert Doppelgang.Target.mana_value(one, o) == 0
    assert graveyard(one, p) == []
    one = one |> act!(:pass) |> State.update_player(p, &%{&1 | mana: %{B: 5}})
    refute {:turn_face_up, o.id} in options(one)

    {_, none} = library(s, p, [])
    none = dread.(none)
    assert down.(none) == [] and none.result == nil

    {_, two} = library(s, p, ["Dark Confidant", "Uro, Titan of Nature's Wrath"])
    two = dread.(two)
    assert [o] = down.(two)
    assert graveyard(two, p) == ["Uro, Titan of Nature's Wrath"]
    two = %{two | priority: p} |> State.update_player(p, &%{&1 | mana: %{B: 2}})
    two = two |> act!({:turn_face_up, o.id}) |> pay()
    assert size(two, o.id) == {2, 1} and two.stack == []
  end

  test "Once Upon a Time may be the very first thing in the first upkeep" do
    {s, p, _} = start()
    {once, s} = give(s, p, "Once Upon a Time")
    assert s.step == :upkeep and :alternative in ways(s, once)
  end

  test "Thieving Skydiver takes the Equipment off the creature that has it, or leaves it there if it's gone",
       %{s: s, p: p, q: q} do
    s = lands(s, p, "Island", 5)
    {elf, s} = put(s, q, "Llanowar Elves")
    {clamp, s} = put(s, q, "Bonesplitter", attached_to: elf)
    {diver, s} = give(s, p, "Thieving Skydiver")

    s =
      s
      |> act!({:cast, diver})
      |> act!(:kick)
      |> act!({:x, 1})
      |> pay()
      |> act!(:pass)
      |> act!(:pass)

    s = act!(s, {:target, {:permanent, clamp}})
    [d] = mine(s, p, "Thieving Skydiver")
    {_, gone} = State.leave_battlefield(s, d, :hand)
    gone = finish(gone)
    assert %{controller: ^p, attached_to: ^elf} = State.permanent(gone, clamp)
    s = finish(s)
    assert %{controller: ^p, attached_to: on} = State.permanent(s, clamp)
    assert on == d.id
  end

  defp finish_exile(s) do
    if decision(s).kind == :exile_cost, do: s |> act!(hd(options(s))) |> finish_exile(), else: s
  end

  test "Cabal Ritual: seven cards, itself not yet among them", %{s: s, p: p} do
    s = lands(s, p, "Swamp", 2)
    {ritual, s} = give(s, p, "Cabal Ritual")
    s = Enum.reduce(1..6, s, fn _, s -> s |> in_graveyard(p, "Forest") |> elem(1) end)
    few = s |> cast(ritual) |> finish()
    assert State.player(few, p).mana == %{B: 3}
    {_, s} = in_graveyard(s, p, "Forest")
    assert (s |> cast(ritual) |> finish() |> State.player(p)).mana == %{B: 5}
  end

  test "Dark Ritual and Entomb", %{s: s, p: p} do
    s = lands(s, p, "Swamp", 1)
    {ids, s} = library(s, p, ["Griselbrand", "Forest", "Brainstorm"])
    {ritual, s} = give(s, p, "Dark Ritual")
    {entomb, s} = give(s, p, "Entomb")
    s = s |> cast(ritual) |> finish()
    assert State.player(s, p).mana == %{B: 3}
    s = s |> cast(entomb) |> act!(:pass) |> act!(:pass)
    assert length(options(s)) >= length(ids)
    s = finish(s)
    assert "Griselbrand" in graveyard(s, p)
    assert count(s, p, :library) == 2
  end
end
