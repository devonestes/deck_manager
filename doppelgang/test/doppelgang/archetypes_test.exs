defmodule Doppelgang.ArchetypesTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Archetypes, Card, Cube, Oracle}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp face(card, name), do: Enum.find(Archetypes.features(card).faces, &(&1.name == name))

  describe "features/1" do
    test "a sacrifice outlet enables sacrifice and dies; a death trigger pays off dies" do
      outlet =
        card("Altar Test {1}{B}\nCreature — Human 1/1\nSacrifice another creature: Scry 1.")

      payoff =
        card(
          "Artist Test {1}{B}\nCreature — Vampire 0/1\nWhenever another creature dies, each opponent loses 1 life."
        )

      assert %{sacrifice: 1.0, dies: 0.6} = face(outlet, "Altar Test").enabler
      assert %{dies: 1.0} = face(payoff, "Artist Test").payoff
    end

    test "blink enables enters, and an enters trigger on itself is a payoff for it" do
      blink =
        card(
          "Flicker Test {1}{W}\nInstant\nExile target creature you control, then return it to the battlefield under its owner's control."
        )

      body =
        card("Body Test {2}{U}\nCreature — Wizard 2/2\nWhen this creature enters, draw a card.")

      assert %{etb: 1.0} = face(blink, "Flicker Test").enabler
      assert %{etb: 0.5} = face(body, "Body Test").payoff
    end

    test "flash and counterspells are instant speed, and read as roles" do
      flash = card("Flash Test {2}{U}\nCreature — Merfolk 2/2\nFlash")
      counter = card("Counter Test {U}{U}\nInstant\nCounter target spell.")

      assert %{instant_speed: 1.0} = face(flash, "Flash Test").enabler
      assert face(counter, "Counter Test").roles.counterspell == 1.0
    end

    test "burn that can hit a player is burn_face and removal; creature-only damage is removal" do
      bolt = card("Bolt Test {R}\nInstant\nBolt Test deals 3 damage to any target.")
      shock = card("Shock Test {R}\nInstant\nShock Test deals 2 damage to target creature.")

      assert %{burn_face: 1.0, removal: _} = face(bolt, "Bolt Test").roles
      refute Map.has_key?(face(shock, "Shock Test").roles, :burn_face)
      assert face(shock, "Shock Test").roles.removal > 0.5
    end

    test "combat damage to a player is a saboteur payoff and evasion enables it" do
      thief = Archetypes.features(Card.get("Thief of Sanity"))
      assert %{saboteur: 1.0} = hd(thief.faces).payoff
      assert %{saboteur: 0.35} = hd(thief.faces).enabler

      ninja = Archetypes.features(Card.get("Ninja of the Deep Hours"))
      assert %{saboteur: 1.0} = hd(ninja.faces).payoff
    end

    test "tokens make a card go wide and a lord rewards it" do
      angel = hd(Archetypes.features(Card.get("Angel of Invention")).faces)
      assert angel.enabler.go_wide == 1.0 and angel.payoff.go_wide == 1.0
      assert angel.roles.wide == 0.8
    end

    test "artifact creatures enable artifacts and card types; counters on each artifact creature pay off" do
      overseer = hd(Archetypes.features(Card.get("Steel Overseer")).faces)
      assert overseer.enabler.artifacts == 1.0 and overseer.enabler.delirium == 0.8
      assert overseer.payoff.artifacts == 1.0
    end

    test "a delirium condition pays off and self-mill enables it" do
      payoff =
        card("""
        Delirium Test {1}{G}
        Creature — Beast 2/2
        This creature gets +2/+2 as long as there are four or more card types among cards in your graveyard.
        """)

      mill = card("Mill Test {1}{G}\nSorcery\nMill three cards.")
      assert %{delirium: 1.0} = face(payoff, "Delirium Test").payoff
      assert %{delirium: 0.8} = face(mill, "Mill Test").enabler
    end

    test "an adventure's face has its own colours and themes" do
      features = Archetypes.features(Card.get("Twining Twins"))

      assert Enum.sort(features.colours) == [:U, :W]
      adventure = Enum.find(features.faces, &(&1.name == "Swift Spiral"))
      assert adventure.colours == [:W] and adventure.enabler.etb == 1.0
    end
  end

  describe "analyse/1 on a tiny list" do
    test "gold cards and mono cards of a pair make its theme stand out" do
      sac = fn n, cost ->
        card("#{n} #{cost}\nCreature — Human 1/1\nSacrifice another creature: Scry 1.")
      end

      filler = fn n, cost -> card("#{n} #{cost}\nCreature — Bear 2/2") end

      cards =
        [sac.("S1", "{B}"), sac.("S2", "{1}{B}"), sac.("S3", "{W}{B}"), sac.("S4", "{1}{W}{B}")] ++
          for(i <- 1..6, do: filler.("R#{i}", "{R}")) ++
          for(i <- 1..6, do: filler.("G#{i}", "{1}{G}"))

      result = Archetypes.analyse(cards)

      assert {:sacrifice, score} =
               Enum.find(result[{:W, :B}].themes, &(elem(&1, 0) == :sacrifice))

      assert score > 0.3
      assert {_, s2} = Enum.find(result[{:R, :G}].themes, &(elem(&1, 0) == :sacrifice))
      assert s2 <= 0

      names = for {n, _} <- Archetypes.fits(cards)[{:W, :B}], do: n
      assert Enum.take(names, 4) |> Enum.sort() == ["S1", "S2", "S3", "S4"]
      refute "S3" in for({n, _} <- Archetypes.fits(cards)[{:R, :G}], do: n)
    end
  end

  describe "the On a Stick archetypes" do
    setup do
      {:ok, result: Archetypes.analyse(Cube.cards(:on_a_stick))}
    end

    defp rank(result, pair, name),
      do: Enum.find_index(result[pair].fits, &(elem(&1, 0) == name))

    test "Twining Twins fits blue-white (blink) and not blue-green", %{result: r} do
      assert rank(r, {:W, :U}, "Twining Twins") < 40

      assert {_, :etb} =
               {nil, elem(Enum.at(r[{:W, :U}].fits, rank(r, {:W, :U}, "Twining Twins")), 4)}

      assert rank(r, {:U, :G}, "Twining Twins") > 60 or rank(r, {:U, :G}, "Twining Twins") == nil
    end

    test "Woe Strider fits white-black (sacrifice) and not blue-black", %{result: r} do
      assert rank(r, {:W, :B}, "Woe Strider") < 10
      assert rank(r, {:U, :B}, "Woe Strider") > 40
    end

    test "white-red is aggro, blue-green tempo, and the themes the owner described lead", %{
      result: r
    } do
      assert {:aggro, share} = hd(r[{:W, :R}].plan)
      assert share >= 0.7
      assert {:tempo, _} = hd(r[{:U, :G}].plan)

      top = fn pair -> r[pair].themes |> hd() |> elem(0) end
      assert top.({:U, :B}) == :saboteur
      assert top.({:U, :R}) == :artifacts
      assert top.({:R, :G}) == :delirium
      assert top.({:W, :G}) == :counters
    end

    test "the key cards sit in their pairs", %{result: r} do
      assert rank(r, {:W, :R}, "Angel of Invention") < 10
      assert rank(r, {:U, :B}, "Thief of Sanity") < 15
      assert rank(r, {:U, :R}, "Steel Overseer") < 20
    end
  end
end
