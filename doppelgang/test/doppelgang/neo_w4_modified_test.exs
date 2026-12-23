defmodule Doppelgang.NeoW4ModifiedTest do
  # Modified creatures (700.9) of Kamigawa: Neon Dynasty, against their text and rulings.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Characteristics, State}

  defp perm(id), do: {:permanent, id}
  defp targets(s), do: for({:target, t} <- options(s), do: t)
  defp pt(s, id), do: size(s, id)
  defp damage(s, id), do: State.permanent(s, id).damage

  describe "what's modified (700.9)" do
    test "a counter of any kind, Equipment whoever controls it, an Aura only of its controller" do
      {s, a, b} = table()
      {renegade, s} = put(s, a, "Upriser Renegade", counters: %{p1p1: 1})
      assert pt(s, renegade) == {2, 4}

      for {name, who, attrs, modified?} <- [
            {"counter", a, [counters: %{stun: 1}], true},
            {"Bonesplitter", b, [], true},
            {"Rancor", a, [], true},
            {"Rancor", b, [], false}
          ] do
        {bears, s} = put(s, a, "Grizzly Bears", attrs)

        s =
          if name == "counter",
            do: s,
            else: s |> put(who, name, attached_to: bears) |> elem(1)

        assert pt(s, renegade) == {if(modified?, do: 4, else: 2), 4}, "#{name} of #{who}"
      end
    end

    test "Upriser Renegade counts only others, only yours, and creatures only" do
      {s, a, b} = table()
      {renegade, s} = put(s, a, "Upriser Renegade")
      {_, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, a, "Sol Ring", counters: %{charge: 1})
      assert pt(s, renegade) == {1, 3}
      {_, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, a, "Ornithopter", counters: %{p1p1: 1})
      assert pt(s, renegade) == {5, 3}
    end
  end

  test "Orochi Merge-Keeper makes {G}{G} only while it's modified" do
    {s, a, _} = table()
    {keeper, s} = put(s, a, "Orochi Merge-Keeper")
    {elf, s} = give(s, a, "Grizzly Bears")
    refute {:cast, elf} in options(s)
    s = State.update_permanent(s, keeper, &%{&1 | counters: %{p1p1: 1}})
    assert length(Characteristics.abilities(s, State.permanent(s, keeper))) == 2
    s = s |> act!({:cast, elf}) |> pay() |> resolve()
    assert [_] = mine(s, a, "Grizzly Bears")
    assert State.permanent(s, keeper).tapped
  end

  test "Guardians of Oboro: modified creatures attack despite defender, itself too" do
    {s, a, _} = start()
    {plain, s} = put(s, a, "Guardians of Oboro")
    s = to_attacks(s)
    refute {:attack, plain} in options(s)

    {s, a, _} = start()
    {guard, s} = put(s, a, "Guardians of Oboro", counters: %{p1p1: 1})
    {other, s} = put(s, a, "Guardians of Oboro")
    s = to_attacks(s)
    assert {:attack, guard} in options(s)
    refute {:attack, other} in options(s)
    # It still has defender (702.3b).
    assert has?(s, guard, :defender)
  end

  describe "as you cast this spell" do
    test "Lethal Exploit: -1/-1 more for each modified creature as it was cast" do
      {s, a, b} = table()
      {bears, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, b, "Grizzly Bears", counters: %{p1p1: 1})
      {victim, s} = put(s, b, "Colossal Dreadmaw")
      {card, s} = give(s, a, "Lethal Exploit")
      s = s |> rich(a) |> cast(card, [perm(victim)])
      # What happens to them after it's cast changes nothing.
      s = State.update_permanent(s, bears, &%{&1 | counters: %{}})
      s = resolve(s)
      assert pt(s, victim) == {2, 2}
    end

    test "Lethal Exploit with none modified is only -2/-2" do
      {s, a, b} = table()
      {victim, s} = put(s, b, "Colossal Dreadmaw")
      {card, s} = give(s, a, "Lethal Exploit")
      s = s |> rich(a) |> cast(card, [perm(victim)]) |> resolve()
      assert pt(s, victim) == {4, 4}
    end

    test "Flame Discharge deals 2 more only if one was controlled once it was cast" do
      for {counters, damage} <- [{%{p1p1: 1}, 3}, {%{}, 1}] do
        {s, a, b} = table()
        {mine, s} = put(s, a, "Grizzly Bears", counters: counters)
        {victim, s} = put(s, b, "Colossal Dreadmaw")
        {card, s} = give(s, a, "Flame Discharge")

        s =
          s |> rich(a) |> act!({:cast, card}) |> act!({:x, 1}) |> act!({:target, perm(victim)})

        s = pay(s)
        s = State.update_permanent(s, mine, &%{&1 | counters: %{}})
        s = resolve(s)
        assert damage(s, victim) == damage
      end
    end

    test "a copy of Flame Discharge wasn't cast, so it has no bonus" do
      {s, a, b} = table()
      {_, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
      {_, s} = put(s, a, "Jin-Gitaxias, Progress Tyrant")
      {victim, s} = put(s, b, "Colossal Dreadmaw")
      {card, s} = give(s, a, "Flame Discharge")
      s = s |> rich(a) |> act!({:cast, card}) |> act!({:x, 1}) |> act!({:target, perm(victim)})
      s = s |> pay() |> act!(:pass) |> act!(:pass)
      # The copy keeps its target, and resolves first.
      s =
        finish(s, fn d ->
          Enum.find(d.options, hd(d.options), &(&1 == {:target, perm(victim)}))
        end)

      assert damage(s, victim) == 1 + 3
    end
  end

  describe "Unforgiving One" do
    setup do
      {s, a, _} = start()
      {one, s} = put(s, a, "Unforgiving One", counters: %{p1p1: 1})
      {elf, s} = in_graveyard(s, a, "Llanowar Elves")
      {bears, s} = in_graveyard(s, a, "Grizzly Bears")
      %{s: s, a: a, one: one, elf: elf, bears: bears}
    end

    test "returns a creature card with mana value up to the modified creatures", c do
      s = c.s |> to_attacks() |> act!({:attack, c.one}) |> act!(:done)
      assert targets(s) == [{:card, c.elf}]
      s = s |> act!({:target, {:card, c.elf}}) |> resolve()
      assert [_] = mine(s, c.a, "Llanowar Elves")
    end

    test "X is counted again as it resolves: the target may have become illegal", c do
      {other, s} = put(c.s, c.a, "Grizzly Bears", counters: %{p1p1: 1})
      s = s |> to_attacks() |> act!({:attack, c.one}) |> act!(:done)
      assert Enum.sort(targets(s)) == Enum.sort([{:card, c.elf}, {:card, c.bears}])
      s = act!(s, {:target, {:card, c.bears}})
      s = s |> State.update_permanent(other, &%{&1 | counters: %{}}) |> resolve()
      assert "Grizzly Bears" in graveyard(s, c.a)
    end
  end

  test "Regent's Authority: a legendary or enchantment creature gets a counter and +1/+1" do
    for {name, base, counter} <- [
          {"Grizzly Bears", {2, 2}, 0},
          {"Isshin, Two Heavens as One", {3, 4}, 1},
          {"Gloomshrieker", {2, 1}, 1},
          # Both: still one counter.
          {"Shigeki, Jukai Visionary", {1, 3}, 1}
        ] do
      {s, a, _} = table()
      {o, s} = put(s, a, name)
      {card, s} = give(s, a, "Regent's Authority")
      s = s |> rich(a) |> cast(card, [perm(o)]) |> resolve()
      {p, t} = base
      assert pt(s, o) == {p + 2, t + 2}
      assert counters(s, o, :p1p1) == counter
    end
  end

  test "Coiling Stalker's counter goes on a creature of yours with no +1/+1 counter" do
    {s, a, b} = start()
    {stalker, s} = put(s, a, "Coiling Stalker")
    {plain, s} = put(s, a, "Grizzly Bears", counters: %{stun: 1})
    {bigger, s} = put(s, a, "Grizzly Bears", counters: %{p1p1: 1})
    {theirs, s} = put(s, b, "Grizzly Bears", tapped: true)
    s = s |> to_attacks() |> attack([stalker]) |> block([])
    s = pass_until(s, &(&1.pending != nil))
    assert Enum.sort(targets(s)) == Enum.sort([perm(stalker), perm(plain)])
    refute perm(bigger) in targets(s) or perm(theirs) in targets(s)
    s = act!(s, {:target, perm(plain)})
    # 608.2b: with a counter put on it meanwhile, it's no longer a legal target.
    other = State.update_permanent(s, plain, &%{&1 | counters: %{p1p1: 1}})
    assert s |> resolve() |> counters(plain, :p1p1) == 1
    assert other |> resolve() |> counters(plain, :p1p1) == 1
  end
end
