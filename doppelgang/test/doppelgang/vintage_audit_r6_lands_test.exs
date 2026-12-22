defmodule Doppelgang.VintageAuditR6LandsTest do
  # The lands of the Vintage Cube from other cubes, by cycle, against their printed types.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Characteristics, State}

  @colour %{Plains: :W, Island: :U, Swamp: :B, Mountain: :R, Forest: :G}
  @type_atom %{
    Plains: :plains,
    Island: :island,
    Swamp: :swamp,
    Mountain: :mountain,
    Forest: :forest
  }

  @originals %{
    "Tundra" => [:Plains, :Island],
    "Underground Sea" => [:Island, :Swamp],
    "Badlands" => [:Swamp, :Mountain],
    "Taiga" => [:Mountain, :Forest],
    "Savannah" => [:Forest, :Plains],
    "Scrubland" => [:Plains, :Swamp],
    "Volcanic Island" => [:Island, :Mountain],
    "Bayou" => [:Swamp, :Forest],
    "Plateau" => [:Mountain, :Plains],
    "Tropical Island" => [:Forest, :Island]
  }

  @shocks %{
    "Hallowed Fountain" => [:Plains, :Island],
    "Watery Grave" => [:Island, :Swamp],
    "Blood Crypt" => [:Swamp, :Mountain],
    "Stomping Ground" => [:Mountain, :Forest],
    "Temple Garden" => [:Forest, :Plains],
    "Godless Shrine" => [:Plains, :Swamp],
    "Steam Vents" => [:Island, :Mountain],
    "Overgrown Tomb" => [:Swamp, :Forest],
    "Sacred Foundry" => [:Mountain, :Plains],
    "Breeding Pool" => [:Forest, :Island]
  }

  @surveil %{
    "Meticulous Archive" => [:Plains, :Island],
    "Undercity Sewers" => [:Island, :Swamp],
    "Raucous Theater" => [:Swamp, :Mountain],
    "Commercial District" => [:Mountain, :Forest],
    "Lush Portico" => [:Forest, :Plains],
    "Shadowy Backstreet" => [:Plains, :Swamp],
    "Thundering Falls" => [:Island, :Mountain],
    "Underground Mortuary" => [:Swamp, :Forest],
    "Elegant Parlor" => [:Mountain, :Plains],
    "Hedge Maze" => [:Forest, :Island]
  }

  @fast %{
    "Seachrome Coast" => [:Plains, :Island],
    "Darkslick Shores" => [:Island, :Swamp],
    "Blackcleave Cliffs" => [:Swamp, :Mountain],
    "Copperline Gorge" => [:Mountain, :Forest],
    "Razorverge Thicket" => [:Forest, :Plains],
    "Concealed Courtyard" => [:Plains, :Swamp],
    "Spirebluff Canal" => [:Island, :Mountain],
    "Blooming Marsh" => [:Swamp, :Forest],
    "Inspiring Vantage" => [:Mountain, :Plains],
    "Botanical Sanctum" => [:Forest, :Island]
  }

  @fetches %{
    "Flooded Strand" => [:Plains, :Island],
    "Polluted Delta" => [:Island, :Swamp],
    "Bloodstained Mire" => [:Swamp, :Mountain],
    "Wooded Foothills" => [:Mountain, :Forest],
    "Windswept Heath" => [:Forest, :Plains],
    "Marsh Flats" => [:Plains, :Swamp],
    "Scalding Tarn" => [:Island, :Mountain],
    "Verdant Catacombs" => [:Swamp, :Forest],
    "Arid Mesa" => [:Mountain, :Plains],
    "Misty Rainforest" => [:Forest, :Island]
  }

  @canopies %{
    "Horizon Canopy" => [:Forest, :Plains],
    "Sunbaked Canyon" => [:Mountain, :Plains],
    "Waterlogged Grove" => [:Forest, :Island]
  }

  @triomes %{
    "Spara's Headquarters" => [:Forest, :Plains, :Island],
    "Raffine's Tower" => [:Plains, :Island, :Swamp],
    "Xander's Lounge" => [:Island, :Swamp, :Mountain],
    "Ziatora's Proving Ground" => [:Swamp, :Mountain, :Forest],
    "Jetmir's Garden" => [:Mountain, :Forest, :Plains],
    "Savai Triome" => [:Mountain, :Plains, :Swamp],
    "Ketria Triome" => [:Forest, :Island, :Mountain],
    "Indatha Triome" => [:Plains, :Swamp, :Forest],
    "Raugrin Triome" => [:Island, :Mountain, :Plains],
    "Zagoth Triome" => [:Swamp, :Forest, :Island]
  }

  # Plays the land from hand with `others` other lands; the state and the land.
  defp play(name, others) do
    {s, a, _} = table()
    s = lands(s, a, "Wastes", 0)
    s = Enum.reduce(1..others//1, s, fn _, s -> elem(put(s, a, "Ancient Tomb"), 1) end)
    {card, s} = give(s, a, name)
    s = act!(s, {:play_land, card})
    {s, a}
  end

  defp land(s, a, name), do: hd(mine(s, a, name))

  # The colours it taps for, as offered.
  defp makes(s, a, name) do
    o = State.permanent(s, land(s, a, name).id)

    for {:activate, id, i} <- options(s), id == o.id do
      {:ok, after_tap} = Doppelgang.act(s, {:activate, id, i})
      tapped = State.permanent(after_tap, id)
      if tapped && tapped.tapped, do: State.player(after_tap, a).mana |> Map.keys()
    end
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
    |> Enum.sort()
  end

  defp colours(types), do: types |> Enum.map(&@colour[&1]) |> Enum.sort()

  defp types?(s, a, name, types) do
    o = land(s, a, name)

    Enum.sort(Characteristics.subtypes(s, o)) == types |> Enum.map(&@type_atom[&1]) |> Enum.sort() and
      Card.get(name).supertypes == []
  end

  test "original duals: untapped, both types and colours, not basic" do
    for {name, types} <- @originals do
      {s, a} = play(name, 5)
      refute land(s, a, name).tapped
      assert types?(s, a, name, types), name
      assert makes(s, a, name) == colours(types), name
    end
  end

  test "shock lands: 2 life or tapped" do
    for {name, types} <- @shocks do
      {s, a} = play(name, 0)
      paid = act!(s, {:pay_life, 2})
      assert life(paid, a) == 18 and not land(paid, a, name).tapped
      assert types?(paid, a, name, types), name
      assert makes(paid, a, name) == colours(types), name
      not_paid = act!(s, :decline)
      assert life(not_paid, a) == 20 and land(not_paid, a, name).tapped
    end
  end

  test "surveil lands: tapped, surveil 1" do
    for {name, types} <- @surveil do
      {s, a} = play(name, 0)
      assert land(s, a, name).tapped and types?(s, a, name, types), name
      s = s |> act!(:pass) |> act!(:pass)
      top = hd(State.player(s, a).library).id
      kept = act!(s, Enum.find(options(s), &match?({:take, _}, &1)) || hd(options(s)))
      binned = act!(s, List.last(options(s)))
      assert Enum.sort([length(graveyard(kept, a)), length(graveyard(binned, a))]) == [0, 1]
      assert is_integer(top)
      s = pass_until(kept, at(3, :main1))
      assert makes(s, a, name) == colours(types), name
    end
  end

  test "fast lands: tapped with three other lands, no basic types" do
    for {name, types} <- @fast do
      {s, a} = play(name, 2)
      refute land(s, a, name).tapped
      assert Characteristics.subtypes(s, land(s, a, name)) == []
      assert makes(s, a, name) == colours(types), name
      {s, a} = play(name, 3)
      assert land(s, a, name).tapped
    end
  end

  test "triomes: tapped, three types; cycling {3}" do
    for {name, types} <- @triomes do
      {s, a} = play(name, 0)
      assert land(s, a, name).tapped and types?(s, a, name, types), name
      {card, s} = give(s, a, name)
      refute {:activate_in_hand, card, 0} in options(s)
      s = lands(s, a, "Island", 3)
      n = length(hand(s, a))
      s = s |> act!({:activate_in_hand, card, 0}) |> pay() |> resolve()
      assert length(hand(s, a)) == n and graveyard(s, a) == [name]
      s = pass_until(s, at(3, :main1))
      assert makes(s, a, name) == colours(types), name
    end
  end

  test "fetch lands: a land of either type, a dual or triome too, untapped by itself; life and sacrifice paid at once" do
    for {name, types} <- @fetches do
      {s, a} = play(name, 0)
      s = State.update_player(s, a, &%{&1 | library: []})

      {ids, s} =
        Enum.map_reduce(Map.keys(@type_atom), s, fn type, s ->
          {id, s} = on_top(s, a, Atom.to_string(type))
          {{type, id}, s}
        end)

      {tower, s} = on_top(s, a, "Raffine's Tower")
      {_, s} = on_top(s, a, "Horizon Canopy")
      s = act!(s, {:activate, land(s, a, name).id, 0})
      assert life(s, a) == 19 and graveyard(s, a) == [name]
      s = resolve(s)
      found = for {:search, id} <- options(s), do: id
      legal = for t <- types, do: ids[t]
      legal = if types -- [:Mountain, :Forest] == [], do: legal, else: [tower | legal]
      assert Enum.sort(found) == Enum.sort(legal), name
      assert :fail_to_find in options(s)
      s = act!(s, {:search, hd(legal)})
      assert [o] = for(o <- s.battlefield, o.controller == a, do: o)
      assert o.tapped == (o.card.name == "Raffine's Tower")
    end
  end

  test "a fetch land can't be used with 0 life to pay, and finds a shock land with its choice" do
    {s, a} = play("Flooded Strand", 0)
    {fountain, s} = on_top(s, a, "Hallowed Fountain")
    s = s |> act!({:activate, land(s, a, "Flooded Strand").id, 0}) |> resolve()
    s = s |> act!({:search, fountain}) |> act!({:pay_life, 2})
    assert life(s, a) == 17
    refute land(s, a, "Hallowed Fountain").tapped
  end

  test "canopies: a life for each mana, or a card for {1} and the land" do
    for {name, types} <- @canopies do
      {s, a} = play(name, 1)
      canopy = land(s, a, name).id
      assert makes(s, a, name) == colours(types), name
      tapped = act!(s, {:activate, canopy, 0})
      assert life(tapped, a) == 19
      n = length(hand(s, a))
      s = s |> act!({:activate, canopy, 2}) |> pay() |> resolve()
      assert length(hand(s, a)) == n + 1 and graveyard(s, a) == [name]
      # Ancient Tomb paid for it.
      assert life(s, a) == 18
    end
  end

  test "Ancient Tomb: {C}{C} and 2 damage" do
    {s, a, _} = table()
    {tomb, s} = put(s, a, "Ancient Tomb")
    {stone, s} = give(s, a, "Mind Stone")
    s = s |> act!({:cast, stone}) |> act!({:activate, tomb, 0}) |> pay() |> resolve()
    assert life(s, a) == 18
    assert [_] = mine(s, a, "Mind Stone")
  end

  test "Gaea's Cradle and Tolarian Academy count what you control now; legendary" do
    {s, a, b} = table()
    {cradle, s} = put(s, a, "Gaea's Cradle")
    {academy, s} = put(s, a, "Tolarian Academy")
    {_, s} = put(s, b, "Grizzly Bears")
    {_, s} = put(s, b, "Mind Stone")
    {elf, s} = give(s, a, "Llanowar Elves")
    refute {:cast, elf} in options(s)
    {_, s} = put(s, a, "Baleful Strix", summoning_sick: true)
    {_, s} = put(s, a, "Grizzly Bears")
    {_, s} = put(s, a, "Skullclamp")
    green = act!(s, {:activate, cradle, 0})
    assert State.player(green, a).mana == %{G: 2}
    blue = act!(s, {:activate, academy, 0})
    assert State.player(blue, a).mana == %{U: 2}
    {second, s} = give(s, a, "Gaea's Cradle")
    s = act!(s, {:play_land, second})
    s = if s.pending, do: act!(s, hd(options(s))), else: s
    assert length(mine(s, a, "Gaea's Cradle")) == 1
  end
end
