defmodule Doppelgang.ActivationTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Characteristics, State}

  defp main(s), do: pass_until(s, at(1, :main1))

  defp activate(s, id, targets \\ []) do
    [index] = for {:activate, ^id, i} <- options(s), do: i
    s = act!(s, {:activate, id, index})
    s = Enum.reduce(targets, s, &act!(&2, {:target, &1}))
    pay(s)
  end

  describe "mana abilities on creatures (605, 302.6)" do
    test "a summoning-sick Llanowar Elves can't tap for mana; one that's been around can" do
      {s, first, _} = start()
      {sick, s} = put(s, first, "Llanowar Elves", summoning_sick: true)
      {ready, s} = put(s, first, "Llanowar Elves")
      s = main(s)
      sources = for {:activate, id, _} <- options(s), do: id
      assert ready in sources
      refute sick in sources
    end

    test "its mana pays for a spell" do
      {s, first, _} = start()
      {_elves, s} = put(s, first, "Llanowar Elves")
      s = lands(s, first, "Forest", 1)
      {bears, s} = give(s, first, "Grizzly Bears")
      s = main(s) |> cast(bears) |> resolve()
      assert Enum.any?(s.battlefield, &(&1.card.name == "Grizzly Bears"))
    end
  end

  describe "removing a counter as a cost" do
    test "Brambleback Brute: its controller chooses which kind of counter to remove" do
      {s, first, second} = start()
      {brute, s} = put(s, first, "Brambleback Brute", counters: %{m1m1: 2, trample: 1})
      {bears, s} = put(s, second, "Grizzly Bears")
      s = s |> lands(first, "Mountain", 2) |> main()
      s = act!(s, {:activate, brute, 0}) |> act!({:target, {:permanent, bears}})
      assert %{kind: :remove_counters_cost, options: options} = decision(s)
      assert Enum.sort(options) == [{:remove_counters, :m1m1}, {:remove_counters, :trample}]
      s = s |> act!({:remove_counters, :m1m1}) |> pay() |> resolve()
      assert State.permanent(s, brute).counters == %{m1m1: 1, trample: 1}
    end
  end

  describe "{T} abilities" do
    test "Prodigal Sorcerer deals 1 damage; the ability uses the stack (602.2)" do
      {s, first, second} = start()
      {sorcerer, s} = put(s, first, "Prodigal Sorcerer")
      {lions, s} = put(s, second, "Savannah Lions")
      s = main(s) |> activate(sorcerer, [{:permanent, lions}])
      assert [%{ability: %{source: ^sorcerer}}] = s.stack
      assert State.permanent(s, sorcerer).tapped
      s = resolve(s)
      refute on_battlefield?(s, lions)
    end

    test "a summoning-sick creature can't use a {T} ability" do
      {s, first, _} = start()
      {sorcerer, s} = put(s, first, "Prodigal Sorcerer", summoning_sick: true)
      s = main(s)
      refute Enum.any?(options(s), &match?({:activate, ^sorcerer, _}, &1))
    end

    test "the ability resolves even if its source has left (113.7a)" do
      {s, first, second} = start()
      {sorcerer, s} = put(s, first, "Prodigal Sorcerer")
      s = main(s) |> activate(sorcerer, [{:player, second}])
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.id == sorcerer))}
      s = resolve(s)
      assert life(s, second) == 19
    end

    test "Royal Assassin can only target a tapped creature, and destroys it" do
      {s, first, second} = start()
      {assassin, s} = put(s, first, "Royal Assassin")
      {_untapped, s} = put(s, second, "Grizzly Bears")
      s = main(s)
      refute Enum.any?(options(s), &match?({:activate, ^assassin, _}, &1))
      {tapped, s} = put(s, second, "Grizzly Bears", tapped: true)
      s = activate(s, assassin, [{:permanent, tapped}]) |> resolve()
      refute on_battlefield?(s, tapped)
    end
  end

  test "Mogg Fanatic is sacrificed as a cost, before its ability resolves (602.2h, 701.17)" do
    {s, first, second} = start()
    {fanatic, s} = put(s, first, "Mogg Fanatic")
    s = main(s) |> activate(fanatic, [{:player, second}])
    refute on_battlefield?(s, fanatic)
    assert "Mogg Fanatic" in graveyard(s, first)
    assert [%{ability: %{}}] = s.stack
    s = resolve(s)
    assert life(s, second) == 19
  end

  test "Frozen Shade's mana ability pumps it, once per activation" do
    {s, first, _} = start()
    {shade, s} = put(s, first, "Frozen Shade")
    s = lands(s, first, "Swamp", 2)
    s = main(s) |> activate(shade) |> resolve() |> activate(shade) |> resolve()
    o = State.permanent(s, shade)
    assert {Characteristics.power(s, o), Characteristics.toughness(s, o)} == {2, 3}
  end

  test "Counterspell can't counter an activated ability" do
    {s, first, second} = start()
    {sorcerer, s} = put(s, first, "Prodigal Sorcerer")
    s = lands(s, second, "Island", 2)
    {counter, s} = give(s, second, "Counterspell")
    s = main(s) |> activate(sorcerer, [{:player, second}]) |> act!(:pass)
    assert s.priority == second
    refute {:cast, counter} in options(s)
  end
end
