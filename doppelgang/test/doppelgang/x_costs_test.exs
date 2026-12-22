defmodule Doppelgang.XCostsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, Object, State}

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  defp bury(s, p, name) do
    object = %Object{id: s.next_id, card: Card.get(name), owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp hand(s, p), do: for(o <- State.hand(s, p), do: o.card.name)

  describe "X in a spell's cost (107.3)" do
    test "X is chosen as it's cast, most first, and paid as generic mana" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 4)
      {_bears, s} = put(s, second, "Grizzly Bears")
      {condescend, s} = give(s, second, "Condescend")
      {opt, s} = give(s, first, "Grizzly Bears")

      s =
        State.update_player(
          s,
          first,
          &%{&1 | hand: Enum.filter(&1.hand, fn o -> o.id == opt end)}
        )

      s = lands(s, second, "Island", 3)
      s = s |> main(first) |> lands(first, "Forest", 2)
      s = s |> act!({:cast, opt}) |> pay()
      s = act!(s, :pass)
      s = act!(s, {:cast, condescend})
      assert %{kind: :choose_x, options: [{:x, 2}, {:x, 1}, {:x, 0}]} = decision(s)
      s = act!(s, {:x, 2})
      s = s |> act!(hd(options(s))) |> pay()

      assert Enum.count(s.battlefield, &(&1.controller == second and &1.tapped)) == 3

      # The caster has four Islands open for {X} = 2: they may pay.
      s = s |> act!(:pass) |> act!(:pass)
      assert %{kind: :pay_unless} = decision(s)
      assert Enum.any?(options(s), &match?({:pay, _}, &1))
    end

    test "Death Denied returns X target creature cards" do
      {s, first, _} = start()
      s = lands(s, first, "Swamp", 4)
      {a, s} = bury(s, first, "Grizzly Bears")
      {b, s} = bury(s, first, "Mulldrifter")
      {denied, s} = give(s, first, "Death Denied")
      s = s |> main(first) |> act!({:cast, denied})
      assert [{:x, 2}, {:x, 1}, {:x, 0}] = options(s)
      s = s |> act!({:x, 2}) |> act!({:target, {:card, a}})
      refute {:target, {:card, a}} in options(s)
      s = s |> act!({:target, {:card, b}}) |> pay() |> resolve()
      assert "Grizzly Bears" in hand(s, first) and "Mulldrifter" in hand(s, first)
    end

    test "Repeal targets a nonland permanent with mana value X" do
      {s, first, second} = start()
      s = lands(s, first, "Island", 3)
      {bears, s} = put(s, second, "Grizzly Bears")
      {repeal, s} = give(s, first, "Repeal")
      s = s |> main(first) |> act!({:cast, repeal})
      # X 2 is the only value with a target; X 0 and 1 have none.
      assert options(s) == [{:x, 2}]
      s = s |> act!({:x, 2}) |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert "Grizzly Bears" in hand(s, second)
    end

    test "Rolling Thunder divides X damage among any number of targets (601.2d)" do
      {s, first, second} = start()
      s = lands(s, first, "Mountain", 6)
      {bears, s} = put(s, second, "Grizzly Bears")
      {thunder, s} = give(s, first, "Rolling Thunder")
      s = s |> main(first) |> act!({:cast, thunder}) |> act!({:x, 4})
      assert %{kind: :target, options: targets} = decision(s)
      # Any number of them, so none at all too.
      assert :done in targets
      s = act!(s, {:target, {:permanent, bears}})
      assert :done in options(s)
      s = act!(s, {:target, {:player, second}})
      s = act!(s, :done)
      assert %{kind: :divide, options: [{:divide, 1}, {:divide, 2}, {:divide, 3}]} = decision(s)
      s = s |> act!({:divide, 2}) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, second) == 18
    end
  end

  describe "X in mana value (202.3e)" do
    test "X counts its chosen value on the stack and 0 everywhere else" do
      hydra = Doppelgang.Card.get("Nyxborn Hydra")
      assert Doppelgang.Card.mana_value(hydra) == 1
      assert Doppelgang.Card.mana_value(hydra, 3) == 4
      assert Doppelgang.Card.mana_value(hydra, nil) == 1
    end
  end

  describe "X in an ability's cost" do
    test "Crypt Rats spends only black mana on X, which may be 0 (107.3)" do
      {s, first, second} = start()
      {rats, s} = put(s, first, "Crypt Rats")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = lands(s, first, "Mountain", 2)
      s = main(s, first)
      activate = Enum.find(options(s), &match?({:activate, ^rats, _}, &1))
      assert options(act!(s, activate)) == [{:x, 0}]
      s = lands(s, first, "Swamp", 2)
      s = act!(s, activate)
      assert options(s) == [{:x, 2}, {:x, 1}, {:x, 0}]
      s = s |> act!({:x, 2}) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      refute on_battlefield?(s, rats)
      assert life(s, first) == 18 and life(s, second) == 18
    end
  end

  describe "amounts worked out as it resolves" do
    test "Focus Fire deals 2 plus the number of creatures you control" do
      {s, first, second} = start()
      {_, s} = put(s, second, "Grizzly Bears")
      {_, s} = put(s, second, "Grizzly Bears")
      {big, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 2})
      s = lands(s, second, "Plains", 1)
      s = s |> to_attacks() |> attack([big]) |> block([])
      {fire, s} = give(s, second, "Focus Fire")
      s = pass_until(s, &(&1.priority == second))
      s = s |> act!({:cast, fire}) |> act!({:target, {:permanent, big}}) |> pay() |> resolve()
      refute on_battlefield?(s, big)
    end

    test "Gray Merchant drains for devotion to black" do
      {s, first, second} = start()
      {_, s} = put(s, first, "Crypt Rats")
      {merchant, s} = give(s, first, "Gray Merchant of Asphodel")
      s = lands(s, first, "Swamp", 5)
      s = s |> main(first) |> cast(merchant) |> resolve() |> resolve()
      # {B}{B} on the Merchant, {B} on the Rats.
      assert life(s, second) == 17
      assert life(s, first) == 23
    end

    test "Basilisk Gate pumps by the number of Gates you control" do
      {s, first, _} = start()
      {gate, s} = put(s, first, "Basilisk Gate")
      {bears, s} = put(s, first, "Grizzly Bears")
      s = lands(s, first, "Forest", 2)
      s = main(s, first)
      s = act!(s, Enum.find(options(s), &match?({:activate, ^gate, 1}, &1)))
      s = s |> act!({:target, {:permanent, bears}}) |> pay() |> resolve()
      assert Characteristics.power(s, State.permanent(s, bears)) == 3
    end

    test "Nested Shambler makes tapped Squirrels equal to its power" do
      {s, first, _} = start()
      {shambler, s} = put(s, first, "Nested Shambler")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = lands(s, first, "Mountain", 1)
      s = s |> main(first) |> cast(bolt, [{:permanent, shambler}]) |> resolve() |> resolve()
      squirrels = for o <- s.battlefield, o.card.name == "Squirrel", do: o
      assert [%{tapped: true}] = squirrels
    end

    test "Nested Shambler counts its power as it last existed, counters included (608.2h)" do
      {s, first, _} = start()
      {shambler, s} = put(s, first, "Nested Shambler", counters: %{p1p1: 2})
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = lands(s, first, "Mountain", 1)
      s = s |> main(first) |> cast(bolt, [{:permanent, shambler}]) |> resolve() |> resolve()
      squirrels = for o <- s.battlefield, o.card.name == "Squirrel", do: o
      assert length(squirrels) == 3
      # They enter tapped: none of them became tapped.
      assert Enum.all?(squirrels, & &1.tapped)
      ids = Enum.map(squirrels, & &1.id)
      tapped = for {:becomes_tapped, id} <- s.events, do: id
      assert Enum.all?(ids, &(&1 not in tapped))
    end

    test "Sparksmith deals damage equal to the number of Goblins" do
      {s, first, second} = start()
      {smith, s} = put(s, first, "Sparksmith")
      {bears, s} = put(s, second, "Grizzly Bears")
      s = main(s, first)
      s = act!(s, Enum.find(options(s), &match?({:activate, ^smith, _}, &1)))
      s = s |> act!({:target, {:permanent, bears}}) |> resolve()
      assert State.permanent(s, bears).damage == 1
      assert life(s, first) == 19
    end
  end
end
