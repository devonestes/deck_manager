defmodule Doppelgang.QuantitiesTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{Card, Casting, Characteristics, Events, Object, Oracle, State}

  defp card(text) do
    {:ok, card, _} = Oracle.parse(text)
    struct!(Card, card)
  end

  defp main(s), do: pass_until(s, at(1, :main1))

  defp give_card(s, p, card) do
    object = %Object{id: s.next_id, card: card, owner: p, controller: p}
    s = State.update_player(s, p, &%{&1 | hand: [object | &1.hand]})
    {object.id, %{s | next_id: s.next_id + 1}}
  end

  defp put_card(s, p, card, attrs \\ []) do
    object = struct!(Object, [id: s.next_id, card: card, owner: p, controller: p] ++ attrs)
    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  # The mana a cost asks for, in all.
  defp total(mana), do: Enum.sum(for m <- mana, do: if(is_integer(m), do: m, else: 1))

  defp tokens(s, name), do: Enum.count(s.battlefield, &(&1.card.name == name))

  describe "amounts of a spell or ability" do
    test "the number of other creatures you control named ~ (Hare Apparent)" do
      {s, first, _} = start()

      hare =
        card(
          "Hare Apparent {1}{W}\nCreature — Rabbit Noble 2/2\nWhen this creature enters, create a number of 1/1 white Rabbit creature tokens equal to the number of other creatures you control named Hare Apparent.\nA deck can have any number of cards named Hare Apparent."
        )

      {_, s} = put_card(s, first, hare)
      {id, s} = give_card(s, first, hare)
      s = s |> lands(first, "Plains", 2) |> main() |> cast(id) |> resolve()
      assert tokens(s, "Hare Apparent") == 2
      assert tokens(s, "Rabbit") == 1
    end

    test "your life total, and the life you gained this turn" do
      {s, first, second} = start()

      cats =
        card(
          "Cat Call {W}\nInstant\nCreate X 2/2 green Wolf creature tokens, where X is your life total."
        )

      {id, s} = give_card(s, first, cats)
      s = s |> lands(first, "Plains", 1) |> Events.apply({:lose_life, first, 17}) |> main()
      s = s |> cast(id) |> resolve()
      assert tokens(s, "Wolf") == 3

      snack =
        card(
          "Midnight Snack {2}{B}\nInstant\nTarget opponent loses X life, where X is the amount of life you gained this turn."
        )

      {id, s} = give_card(s, first, snack)
      s = s |> lands(first, "Swamp", 3) |> Events.apply({:gain_life, first, 4})
      s = s |> cast(id, [{:player, second}]) |> resolve()
      assert life(s, second) == 16
    end

    test "a characteristic-defining power counts cards in your opponents' graveyards" do
      {s, first, second} = start()

      aberration =
        card(
          "Consuming Aberration {3}{U}{B}\nCreature — Horror */*\nConsuming Aberration's power and toughness are each equal to the number of cards in your opponents' graveyards."
        )

      {id, s} = put_card(s, first, aberration)
      assert Characteristics.power(s, State.permanent(s, id)) == 0
      {_, s} = put(s, second, "Plains")
      s = State.update_player(s, second, &%{&1 | graveyard: Enum.take(&1.library, 3)})
      assert Characteristics.power(s, State.permanent(s, id)) == 3
      assert Characteristics.toughness(s, State.permanent(s, id)) == 3
    end

    test "a different mana value among nonland permanents, and a land count for tokens" do
      {s, first, _} = start()
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Llanowar Elves")
      {_, s} = put(s, first, "Grizzly Bears")

      insight =
        card(
          "Lunar Insight {2}{U}\nSorcery\nDraw a card for each different mana value among nonland permanents you control."
        )

      {id, s} = give_card(s, first, insight)
      s = lands(s, first, "Island", 3)
      hand = length(State.hand(s, first))
      s = s |> main() |> cast(id) |> resolve()
      assert length(State.hand(s, first)) == hand - 1 + 2

      bounty =
        card(
          "Brass's Bounty {6}{R}\nSorcery\nFor each land you control, create a Treasure token."
        )

      {id, s} = give_card(s, first, bounty)
      s = lands(s, first, "Mountain", 7)
      lands = Enum.count(s.battlefield, &(&1.card.name in ["Island", "Mountain"]))
      s = s |> cast(id) |> resolve()
      assert tokens(s, "Treasure") == lands
    end

    test "excess damage dealt to the creature this way" do
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")

      negotiation =
        card(
          "Goblin Negotiation {X}{R}{R}\nSorcery\nGoblin Negotiation deals X damage to target creature. Create a number of 1/1 red Goblin creature tokens equal to the amount of excess damage dealt to that creature this way."
        )

      {id, s} = give_card(s, first, negotiation)
      s = s |> lands(first, "Mountain", 6) |> main()

      s =
        s
        |> act!({:cast, id})
        |> act!({:x, 4})
        |> act!({:target, {:permanent, bears}})
        |> pay()
        |> resolve()

      refute on_battlefield?(s, bears)
      assert tokens(s, "Goblin") == 2
    end
  end

  describe "for each" do
    test "draw a card for each creature with a counter, and those creatures gain indestructible" do
      {s, first, _} = start()
      {a, s} = put(s, first, "Grizzly Bears", counters: %{p1p1: 1})
      {b, s} = put(s, first, "Llanowar Elves")

      call =
        card(
          "Inspiring Call {2}{G}\nInstant\nDraw a card for each creature you control with a +1/+1 counter on it. Those creatures gain indestructible until end of turn."
        )

      {id, s} = give_card(s, first, call)
      s = lands(s, first, "Forest", 3)
      hand = length(State.hand(s, first))
      s = s |> main() |> cast(id) |> resolve()
      assert length(State.hand(s, first)) == hand
      assert Characteristics.has?(s, State.permanent(s, a), :indestructible)
      refute Characteristics.has?(s, State.permanent(s, b), :indestructible)
    end

    test "gain life for each attacking Elf, an Aura's \"for each Forest you control\"" do
      {:ok, dwynen, _} =
        Oracle.parse(
          "Dwynen {2}{G}{G}\nLegendary Creature — Elf Warrior 3/4\nWhenever Dwynen attacks, you gain 1 life for each attacking Elf you control."
        )

      assert [%{effects: [{:gain_life, {:amount, {:count, {:permanent, filters}}}, :you}]}] =
               dwynen.triggers

      assert {:subtype, :elf} in filters and :attacking in filters

      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")

      armor =
        card(
          "Blanchwood Armor {2}{G}\nEnchantment — Aura\nEnchant creature\nEnchanted creature gets +1/+1 for each Forest you control."
        )

      {_, s} = put_card(s, first, armor, attached_to: bears)
      s = lands(s, first, "Forest", 3)
      assert Characteristics.power(s, State.permanent(s, bears)) == 5
    end
  end

  describe "cost reductions" do
    test "costs {X} less, where X is the total power of creatures you control (Ghalta)" do
      {s, first, _} = start()

      ghalta =
        card(
          "Ghalta {10}{G}{G}\nLegendary Creature — Elder Dinosaur 12/12\nThis spell costs {X} less to cast, where X is the total power of creatures you control."
        )

      {mana, _} = Casting.reduced(s, first, ghalta, Casting.costs(ghalta, :normal))
      assert total(mana) == 12
      {_, s} = put(s, first, "Grizzly Bears")
      {_, s} = put(s, first, "Grizzly Bears")
      {mana, _} = Casting.reduced(s, first, ghalta, Casting.costs(ghalta, :normal))
      assert total(mana) == 8
    end

    test "costs less if you control a Wizard" do
      {s, first, _} = start()

      epiphany =
        card(
          "Arcane Epiphany {3}{U}{U}\nInstant\nThis spell costs {1} less to cast if you control a Wizard.\nDraw three cards."
        )

      assert epiphany.cost_reductions == [
               {1, {:if, {:control, {:permanent, [subtype: :wizard]}}}}
             ]

      {mana, _} = Casting.reduced(s, first, epiphany, Casting.costs(epiphany, :normal))
      assert total(mana) == 5
      wizard = card("Drake Hatcher {1}{U}\nCreature — Human Wizard 1/3\nVigilance")
      {_, s} = put_card(s, first, wizard)
      {mana, _} = Casting.reduced(s, first, epiphany, Casting.costs(epiphany, :normal))
      assert total(mana) == 4
    end

    test "costs {3} less if it targets a tapped creature" do
      rebuke =
        card(
          "Luminous Rebuke {4}{W}\nInstant\nThis spell costs {3} less to cast if it targets a tapped creature.\nDestroy target creature."
        )

      {s, first, second} = start()
      {tapped, s} = put(s, second, "Grizzly Bears", tapped: true)
      {id, s} = give_card(s, first, rebuke)
      s = s |> lands(first, "Plains", 2) |> main()
      assert {:cast, id} in options(s)
      s = s |> act!({:cast, id}) |> act!({:target, {:permanent, tapped}}) |> pay() |> resolve()
      refute on_battlefield?(s, tapped)

      {s, first, second} = start()
      {untapped, s} = put(s, second, "Grizzly Bears")
      {id, s} = give_card(s, first, rebuke)
      s = s |> lands(first, "Plains", 2) |> main()
      refute {:cast, id} in options(s)
      assert on_battlefield?(s, untapped)
    end
  end

  describe "that much and that many" do
    test "an opponent loses life: you gain that much; combat damage: that many tokens" do
      {s, first, second} = start()

      conqueror =
        card(
          "Bloodthirsty Conqueror {3}{B}{B}\nCreature — Vampire Knight 5/5\nWhenever an opponent loses life, you gain that much life."
        )

      {_, s} = put_card(s, first, conqueror)
      bolt = card("Bolt {R}\nInstant\nBolt deals 3 damage to target player.")
      {id, s} = give_card(s, first, bolt)
      s = s |> lands(first, "Mountain", 1) |> Events.apply({:lose_life, first, 2}) |> main()
      s = s |> cast(id, [{:player, second}]) |> resolve()
      assert life(s, second) == 17
      assert life(s, first) == 21
    end
  end

  describe "conditional damage and several targets" do
    test "if target player has exactly 10 life" do
      rite =
        card(
          "Hidetsugu's Second Rite {3}{R}\nInstant\nIf target player has exactly 10 life, Hidetsugu's Second Rite deals 10 damage to that player."
        )

      {s, first, second} = start()
      {id, s} = give_card(s, first, rite)

      s =
        s
        |> lands(first, "Mountain", 4)
        |> State.update_player(second, &%{&1 | life: 10})
        |> main()

      s = s |> cast(id, [{:player, second}]) |> resolve()
      assert life(s, second) == 0 or s.result != nil

      {s, first, second} = start()
      {id, s} = give_card(s, first, rite)

      s =
        s
        |> lands(first, "Mountain", 4)
        |> State.update_player(second, &%{&1 | life: 11})
        |> main()

      s = s |> cast(id, [{:player, second}]) |> resolve()
      assert life(s, second) == 11
    end

    test "damage to any target and to each of up to two other targets" do
      {:ok, dragon, _} =
        Oracle.parse(
          "Drakuseth {4}{R}{R}{R}\nLegendary Creature — Dragon 7/7\nFlying\nWhenever Drakuseth attacks, Drakuseth deals 4 damage to any target and 3 damage to each of up to two other targets."
        )

      assert [
               %{
                 targets: [:any, {:up_to, {:other, :any}}, {:up_to, {:other, :any}}],
                 effects: effects
               }
             ] =
               dragon.triggers

      assert effects == [{:at_once, 3}, {:damage, 4, 0}, {:damage, 3, 1}, {:damage, 3, 2}]

      # The other targets are different ones (115.3).
      {s, first, second} = start()
      {bears, s} = put(s, second, "Grizzly Bears")

      volley =
        card(
          "Volley {R}\nInstant\nVolley deals 4 damage to any target and 3 damage to each of up to two other targets."
        )

      {id, s} = give_card(s, first, volley)
      s = s |> lands(first, "Mountain", 1) |> main()
      s = s |> act!({:cast, id}) |> act!({:target, {:player, second}})
      refute {:target, {:player, second}} in options(s)
      s = s |> act!({:target, {:permanent, bears}}) |> act!(:no_target) |> pay() |> resolve()
      refute on_battlefield?(s, bears)
      assert life(s, second) == 16
    end
  end

  describe "that many and costs" do
    test "that many tokens, that many counters, tapping ten untapped Elves" do
      {:ok, lathril, _} =
        Oracle.parse(
          "Lathril {2}{B}{G}\nLegendary Creature — Elf Noble 2/3\nMenace\nWhenever Lathril deals combat damage to a player, create that many 1/1 green Elf Warrior creature tokens.\n{T}, Tap ten untapped Elves you control: Each opponent loses 10 life and you gain 10 life."
        )

      assert [%{effects: [{:create_tokens, {:amount, :event}, "Elf Warrior"}]}] = lathril.triggers
      assert [%{cost: [:tap | taps]}] = lathril.abilities
      assert length(taps) == 10 and Enum.all?(taps, &match?({:tap_a, {:permanent, _}}, &1))

      {:ok, hatcher, _} =
        Oracle.parse(
          "Drake Hatcher {1}{U}\nCreature — Human Wizard 1/3\nWhenever this creature deals combat damage to a player, put that many incubation counters on it."
        )

      assert [%{effects: [{:put_counters, :incubation, {:amount, :event}, :source}]}] =
               hatcher.triggers
    end

    test "a creature you control dealing combat damage during your turn (Quilled Greatwurm)" do
      {:ok, wurm, _} =
        Oracle.parse(
          "Quilled Greatwurm {4}{G}{G}\nCreature — Wurm 7/7\nTrample\nWhenever a creature you control deals combat damage during your turn, put that many +1/+1 counters on it."
        )

      assert [
               %{
                 when:
                   {:deals_damage, {:creature, [controller: :you]},
                    %{turn: :you, damage: :combat}}
               }
             ] =
               wurm.triggers
    end

    test "Genesis Wave: reveal X, put permanents with mana value X or less onto the battlefield" do
      {s, first, _} =
        start(
          ["Grizzly Bears", "Plains", "Lightning Bolt"]
          |> List.duplicate(20)
          |> Enum.concat()
          |> then(&[&1, &1])
        )

      wave =
        card(
          "Genesis Wave {X}{G}{G}{G}\nSorcery\nReveal the top X cards of your library. You may put any number of permanent cards with mana value X or less from among them onto the battlefield. Then put all cards revealed this way that weren't put onto the battlefield into your graveyard."
        )

      {id, s} = give_card(s, first, wave)
      s = s |> lands(first, "Forest", 5) |> main()
      s = s |> act!({:cast, id}) |> act!({:x, 2}) |> pay() |> resolve()
      assert %{kind: :dig, options: options} = decision(s)
      {:take, all} = Enum.max_by(options, fn {:take, ids} -> length(ids) end)
      s = act!(s, {:take, all})
      assert length(s.battlefield) >= 5 + length(all)
      assert length(State.player(s, first).graveyard) + length(all) >= 2
    end
  end

  describe "spells cast this turn" do
    test "copy it for each other instant and sorcery spell cast before it (Thousand-Year Storm)" do
      {s, first, second} = start()

      storm =
        card(
          "Thousand-Year Storm {4}{U}{R}\nEnchantment\nWhenever you cast an instant or sorcery spell, copy it for each other instant and sorcery spell you've cast before it this turn. You may choose new targets for the copies."
        )

      {_, s} = put_card(s, first, storm)
      {a, s} = give(s, first, "Lightning Bolt")
      {b, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Mountain", 3) |> main()
      s = s |> act!({:cast, a}) |> act!({:target, {:player, second}}) |> pay()
      s = pass_until(s, &(&1.stack |> length() <= 1 and &1.pending == nil))
      s = s |> act!({:cast, b}) |> act!({:target, {:player, second}}) |> pay()

      s =
        pass_until(
          s,
          &(&1.pending != nil or Enum.any?(&1.events, fn e -> match?({:copy, _, _, _}, e) end))
        )

      assert Enum.count(s.events, &match?({:copy, _, _, _}, &1)) == 1
    end
  end
end
