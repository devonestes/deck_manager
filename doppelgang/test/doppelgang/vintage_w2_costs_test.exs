defmodule Doppelgang.VintageW2CostsTest do
  @moduledoc "Vintage Cube costs: alternative, additional, kicked, reduced; and when spells may be cast."
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Characteristics, MadeUp, State}

  setup do
    {s, p, q} = start()
    %{s: pass_until(s, at(1, :main1)), p: p, q: q}
  end

  @bear "Test Bear {1}{G}\nCreature — Bear 2/2"
  @legend "Test Legend {4}{W}{W}\nLegendary Creature — Human 2/2"

  defp named(s, name), do: Enum.find(s.battlefield, &(&1.card.name == name))
  defp size(s, name), do: Characteristics.power_toughness(s, named(s, name))

  # Takes what `choose` picks from each decision until the stack is empty.
  defp finish(s, choose \\ &hd(&1.options)) do
    cond do
      s.pending != nil -> s |> act!(choose.(decision(s))) |> finish(choose)
      s.stack == [] -> s
      true -> s |> act!(:pass) |> finish(choose)
    end
  end

  describe "alternative costs" do
    test "Force of Will: 1 life and a blue card", %{s: s, p: p, q: q} do
      s = lands(s, p, "Forest", 2)
      {bear, s} = MadeUp.into(s, p, :hand, MadeUp.card(@bear))
      {force, s} = give(s, q, "Force of Will")
      s = s |> cast(bear) |> act!(:pass)
      # Not without another blue card.
      refute Enum.any?(options(s), &match?({:cast_with, ^force, _}, &1))
      {brain, s} = give(s, q, "Counterspell")
      s = act!(s, {:cast_with, force, :alternative})
      s = act!(s, {:target, {:spell, bear_spell(s)}})
      s = act!(s, {:exile, brain})
      assert life(s, q) == 19
      s = resolve(s)
      assert "Test Bear" in graveyard(s, p)
      assert [%{card: %{name: "Counterspell"}}] = State.player(s, q).exile
    end

    defp bear_spell(s), do: Enum.find(s.stack, &(&1.card.name == "Test Bear")).id

    test "Force of Negation and Force of Vigor only when it's not your turn",
         %{s: s, p: p, q: q} do
      {_, s} = put(s, q, "Mana Crypt")
      {_, s} = put(s, p, "Mana Crypt")

      for {player, there?} <- [{p, false}, {q, true}] do
        {force, s} = give(s, player, "Force of Vigor")
        {_, s} = give(s, player, "Llanowar Elves")
        s = if player == q, do: act!(s, :pass), else: s
        assert {:cast_with, force, :alternative} in options(s) == there?
      end
    end

    test "Gush returns two Islands", %{s: s, p: p} do
      {gush, s} = give(s, p, "Gush")
      {_, s} = put(s, p, "Island")
      refute {:cast_with, gush, :alternative} in options(s)
      {_, s} = put(s, p, "Volcanic Island", tapped: true)
      hand = length(State.hand(s, p))
      s = s |> act!({:cast_with, gush, :alternative}) |> finish()
      assert s.battlefield == []
      # One spell out, two lands and two cards in.
      assert length(State.hand(s, p)) == hand + 3
    end

    test "Mine Collapse sacrifices a Mountain on its caster's turn", %{s: s, p: p, q: q} do
      {_, s} = put(s, p, "Mountain")
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {mine, s} = give(s, p, "Mine Collapse")
      s = act!(s, {:cast_with, mine, :alternative})
      s = s |> act!({:target, {:permanent, bear}}) |> finish()
      assert graveyard(s, p) == ["Mine Collapse", "Mountain"]
      refute on_battlefield?(s, bear)
    end

    test "Once Upon a Time is free only as the first spell of the game", %{s: s, p: p} do
      {once, s} = give(s, p, "Once Upon a Time")
      {again, s} = give(s, p, "Once Upon a Time")
      s = act!(s, {:cast_with, once, :alternative})
      s = finish(s)
      refute {:cast_with, again, :alternative} in options(s)
    end
  end

  describe "pay X life" do
    test "Toxic Deluge shrinks everything by the life paid", %{s: s, p: p, q: q} do
      s = lands(s, p, "Swamp", 3)
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {tough, s} = put(s, q, "Vivi Ornitier")
      {deluge, s} = give(s, p, "Toxic Deluge")
      s = act!(s, {:cast, deluge})
      assert decision(s).kind == :choose_x
      assert {:x, 20} in options(s) and {:x, 0} in options(s) and {:x, 21} not in options(s)
      s = s |> act!({:x, 2}) |> pay()
      assert life(s, p) == 18
      s = resolve(s)
      refute on_battlefield?(s, bear)
      assert on_battlefield?(s, tough)
    end

    test "Fire Covenant divides X among its targets", %{s: s, p: p, q: q} do
      s = s |> lands(p, "Badlands", 3)
      {a, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {b, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {covenant, s} = give(s, p, "Fire Covenant")
      s = s |> act!({:cast, covenant}) |> act!({:x, 4})
      s = s |> act!({:target, {:permanent, a}}) |> act!({:target, {:permanent, b}})
      s = s |> act!(:done) |> act!({:divide, 2}) |> pay() |> resolve()
      refute on_battlefield?(s, a) or on_battlefield?(s, b)
      assert life(s, p) == 16
    end

    test "the life left must do for lands that cost life", %{s: s, p: p} do
      s = s |> lands(p, "Mana Confluence", 3) |> State.update_player(p, &%{&1 | life: 6})
      {deluge, s} = give(s, p, "Toxic Deluge")
      s = act!(s, {:cast, deluge})
      # Three of it for the mana, and not the last.
      assert options(s) == for(n <- 2..0//-1, do: {:x, n})
      s = s |> act!({:x, 2}) |> pay()
      assert life(s, p) == 1
    end

    test "Vicious Rivalry destroys artifacts and creatures of mana value X or less",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Bayou", 4)
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {crypt, s} = put(s, q, "Mana Crypt")
      {vivi, s} = put(s, q, "Vivi Ornitier")
      {rivalry, s} = give(s, p, "Vicious Rivalry")
      s = s |> act!({:cast, rivalry}) |> act!({:x, 2}) |> pay() |> resolve()
      refute on_battlefield?(s, bear) or on_battlefield?(s, crypt)
      assert on_battlefield?(s, vivi)
      assert life(s, p) == 18
    end
  end

  describe "kicker" do
    test "Thieving Skydiver takes an artifact of mana value X or less, attaching Equipment",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Island", 4)
      {sword, s} = put(s, q, "Bonesplitter")
      {big, s} = put(s, q, "Relic of Sauron")
      {thief, s} = give(s, p, "Thieving Skydiver")
      s = s |> act!({:cast, thief}) |> act!(:kick)
      assert options(s) == [{:x, 2}, {:x, 1}]
      s = s |> act!({:x, 2}) |> pay()
      s = act!(s, :pass)
      s = act!(s, :pass)
      assert {:target, {:permanent, sword}} in options(s)
      refute {:target, {:permanent, big}} in options(s)
      s = s |> act!({:target, {:permanent, sword}}) |> resolve()
      sword = State.permanent(s, sword)
      assert sword.controller == p
      assert sword.attached_to == named(s, "Thieving Skydiver").id
    end

    test "Thieving Skydiver isn't kicked with no mana for X", %{s: s, p: p} do
      s = lands(s, p, "Island", 2)
      {thief, s} = give(s, p, "Thieving Skydiver")
      s = act!(s, {:cast, thief})
      assert decision(s).kind == :pay
    end

    test "Everflowing Chalice counts the times it was kicked", %{s: s, p: p} do
      s = lands(s, p, "Forest", 5)
      {chalice, s} = give(s, p, "Everflowing Chalice")
      s = act!(s, {:cast, chalice})
      assert options(s) == for(n <- 2..0//-1, do: {:multikicker, n})
      s = s |> act!({:multikicker, 2}) |> pay() |> resolve()
      chalice = named(s, "Everflowing Chalice")
      assert chalice.counters == %{charge: 2}
      s = act!(s, {:activate, chalice.id, 0})
      assert State.player(s, p).mana[:C] == 2
    end

    test "Everflowing Chalice not kicked costs nothing and makes nothing", %{s: s, p: p} do
      {chalice, s} = give(s, p, "Everflowing Chalice")
      s = s |> cast(chalice) |> resolve()
      assert named(s, "Everflowing Chalice").counters in [%{}, %{charge: 0}]
      refute Enum.any?(options(s), &match?({:activate, _, _}, &1))
    end

    test "Batroc deals his power to up to as many targets", %{s: s, p: p, q: q} do
      s = lands(s, p, "Mountain", 6)
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      {batroc, s} = give(s, p, "Batroc the Leaper")
      s = s |> act!({:cast, batroc}) |> act!({:multikicker, 2}) |> pay()
      s = s |> act!(:pass) |> act!(:pass)
      assert size(s, "Batroc the Leaper") == {4, 4}
      s = act!(s, {:target, {:permanent, bear}})
      refute {:target, {:permanent, bear}} in options(s)
      s = s |> act!({:target, {:player, q}}) |> resolve()
      assert life(s, q) == 16
      refute on_battlefield?(s, bear)
    end
  end

  describe "colours and types counted" do
    test "Prismatic Ending exiles by the colours spent", %{s: s, p: p, q: q} do
      s = s |> lands(p, "Plains", 2) |> lands(p, "Swamp", 1)
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))

      for {x, gone?} <- [{1, true}, {0, false}] do
        {ending, s} = give(s, p, "Prismatic Ending")
        s = s |> act!({:cast, ending}) |> act!({:x, x})
        s = act!(s, {:target, {:permanent, bear}})
        s = finish(s, fn d -> Enum.find(d.options, hd(d.options), &swamp?(s, &1)) end)
        assert on_battlefield?(s, bear) != gone?
      end
    end

    defp swamp?(s, {:activate, id, _}), do: State.permanent(s, id).card.name == "Swamp"
    defp swamp?(_s, _option), do: false

    test "Leyline Binding costs less for each basic land type", %{s: s, p: p, q: q} do
      s = lands(s, p, "Plains", 1)
      {binding, s} = give(s, p, "Leyline Binding")
      s = s |> lands(p, "Tundra", 1) |> lands(p, "Plains", 1)
      refute {:cast, binding} in options(s)
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      # Four types: {1}{W}.
      s = %{s | battlefield: Enum.reject(s.battlefield, &(&1.card.name == "Plains"))}
      s = lands(s, p, "Bayou", 1)
      s = cast(s, binding)
      s = finish(s)
      refute on_battlefield?(s, bear)
      assert Characteristics.domain(s, p) == 4
    end

    test "Pest Infestation: X destroyed, twice X made", %{s: s, p: p, q: q} do
      s = lands(s, p, "Forest", 5)
      {crypt, s} = put(s, q, "Mana Crypt")
      {pest, s} = give(s, p, "Pest Infestation")
      s = s |> act!({:cast, pest}) |> act!({:x, 2})
      s = s |> act!({:target, {:permanent, crypt}}) |> finish()
      refute on_battlefield?(s, crypt)
      assert Enum.count(s.battlefield, &(&1.card.name =~ "Pest")) == 4
    end
  end

  describe "abilities that cost less" do
    test "Forensic Gadgeteer: artifacts', never under one mana", %{s: s, p: p} do
      {_, s} = put(s, p, "Forensic Gadgeteer")
      {relic, s} = put(s, p, "Relic of Sauron")
      s = lands(s, p, "Island", 2)
      # {3}, {T} for {2}.
      s = act!(s, {:activate, relic, 1})
      s = pay(s)
      assert Enum.all?(s.battlefield, &(&1.tapped or &1.card.name == "Forensic Gadgeteer"))
    end

    test "Zirda: {2} less, but one mana is left", %{s: s, p: p} do
      {zirda, s} = put(s, p, "Zirda, the Dawnwaker")
      {bear, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@bear))
      refute {:activate, zirda, 0} in options(s)
      s = lands(s, p, "Plains", 1)
      s = act!(s, {:activate, zirda, 0})
      s = s |> act!({:target, {:permanent, bear}}) |> pay()
      assert Enum.count(s.battlefield, & &1.tapped) == 2
    end

    test "Otawara and Boseiju: {1} less for each legendary creature", %{s: s, p: p, q: q} do
      s = lands(s, p, "Island", 3)
      {otawara, s} = give(s, p, "Otawara, Soaring City")
      {bear, s} = MadeUp.into(s, q, :battlefield, MadeUp.card(@bear))
      refute {:activate_in_hand, otawara, 0} in options(s)
      {_, s} = MadeUp.into(s, p, :battlefield, MadeUp.card(@legend))
      s = act!(s, {:activate_in_hand, otawara, 0})
      s = s |> act!({:target, {:permanent, bear}}) |> pay() |> resolve()
      refute on_battlefield?(s, bear)
      assert "Otawara, Soaring City" in graveyard(s, p)
    end

    test "Boseiju's victim's controller finds a land with a basic land type",
         %{s: s, p: p, q: q} do
      s = lands(s, p, "Forest", 2)
      {boseiju, s} = give(s, p, "Boseiju, Who Endures")
      {crypt, s} = put(s, q, "Mana Crypt")
      s = act!(s, {:activate_in_hand, boseiju, 0})
      s = s |> act!({:target, {:permanent, crypt}}) |> pay() |> act!(:pass) |> act!(:pass)
      # They may search (or not).
      assert %{player: ^q, kind: :may} = decision(s)
      s = act!(s, :yes)
      assert decision(s).player == q
      s = act!(s, hd(options(s)))
      assert %{controller: ^q, tapped: false} = named(s, "Plains")
      refute on_battlefield?(s, crypt)
    end

    test "Bilbo's spells from other zones cost {1} less", %{s: s, p: p} do
      {_, s} =
        MadeUp.into(s, p, :battlefield, %{
          MadeUp.card(@bear)
          | spell_costs: [
              %{
                who: :you,
                of: [],
                n: -1,
                per: nil,
                first: false,
                from: {:not, :hand},
                mana: nil,
                targets: nil
              }
            ]
        })

      s = lands(s, p, "Island", 1)
      {hand, s} = give(s, p, "Think Twice")
      {back, s} = MadeUp.into(s, p, :graveyard, "Think Twice")
      refute {:cast, hand} in options(s)
      refute {:flashback, back} in options(s)
      s = lands(s, p, "Island", 1)
      assert {:flashback, back} in options(s)
    end
  end

  describe "when spells may be cast" do
    test "Teferi's opponents cast only as sorceries; his controller's sorceries have flash",
         %{s: s, p: p, q: q} do
      {teferi, s} = put(s, p, "Teferi, Time Raveler", counters: %{loyalty: 4})
      s = s |> lands(q, "Mountain", 1) |> lands(p, "Swamp", 3)
      {bolt, s} = give(s, q, "Lightning Bolt")
      s = act!(s, {:activate, teferi, 0})
      s = resolve(s)
      s = act!(s, :pass)
      refute {:cast, bolt} in options(s)
      s = pass_until(s, at(2, :upkeep))
      {deluge, s} = give(s, p, "Toxic Deluge")
      s = pass_until(s, &(&1.turn == 2 and &1.priority == p))
      assert {:cast, deluge} in options(s)
      s = pass_until(s, &(&1.turn == 2 and &1.step == :main1 and &1.priority == q))
      assert {:cast, bolt} in options(s)
      s = pass_until(s, at(3, :upkeep))
      refute {:cast, deluge} in options(s)
    end

    test "Fastbond: any number of lands, 1 damage for each after the first", %{s: s, p: p} do
      {_, s} = put(s, p, "Fastbond")

      s =
        Enum.reduce(1..3, s, fn _, s ->
          s |> act!(Enum.find(options(s), &match?({:play_land, _}, &1))) |> resolve()
        end)

      assert life(s, p) == 18
      assert length(s.battlefield) == 4
    end
  end

  test "a reduction is taken off X too", %{s: s, p: p} do
    s = lands(s, p, "Mountain", 3)

    less = %{
      who: :you,
      of: [{:types, [:sorcery]}],
      n: -1,
      per: nil,
      first: false,
      from: nil,
      mana: nil,
      targets: nil
    }

    electromancer = %{MadeUp.card(@bear) | spell_costs: [less]}
    {_, s} = MadeUp.into(s, p, :battlefield, electromancer)
    blaze = MadeUp.card("Test Blaze {X}{R}\nSorcery\nTest Blaze deals X damage to any target.")
    {blaze, s} = MadeUp.into(s, p, :hand, blaze)
    s = act!(s, {:cast, blaze})
    assert {:x, 3} in options(s) and {:x, 4} not in options(s)
    s = s |> act!({:x, 3}) |> act!({:target, {:player, p}}) |> pay() |> resolve()
    assert life(s, p) == 17
    assert Card.get("Mountain").types == [:land]
  end
end
