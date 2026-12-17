defmodule Doppelgang.OnAStickR4OneoffsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.State

  defp main(s, p),
    do: s |> pass_until(at(1, :main1)) |> State.update_player(p, &%{&1 | lands_played: 1})

  describe "Dr. Leonard \"Bones\" McCoy" do
    test "\"Dr. McCoy\" is its shortened name (201.4b)" do
      {:ok, card, _} =
        Doppelgang.Oracle.parse("""
        Dr. Leonard "Bones" McCoy {1}{G}{G}
        Legendary Creature — Human Doctor 3/2
        When Dr. McCoy enters, draw a card.
        """)

      assert [%{when: {:enters, :self, _}}] = card.triggers
    end

    test "a creature chosen that dies this turn returns at the next end step with a counter" do
      {s, first, _} = start()
      {bears, s} = put(s, first, "Grizzly Bears")
      {mccoy, s} = give(s, first, "Dr. Leonard \"Bones\" McCoy")
      {bolt, s} = give(s, first, "Lightning Bolt")
      s = s |> lands(first, "Forest", 3) |> lands(first, "Mountain", 1) |> main(first)
      s = s |> act!({:cast, mccoy}) |> pay() |> resolve()
      s = s |> act!({:modes, [1]}) |> act!({:target, {:permanent, bears}}) |> resolve()
      s = s |> cast(bolt, [{:permanent, bears}]) |> resolve()
      assert "Grizzly Bears" in graveyard(s, first)

      s = pass_until(s, &(&1.step == :end and &1.stack != []))
      s = resolve(s)
      refute "Grizzly Bears" in graveyard(s, first)
      returned = Enum.find(s.battlefield, &(&1.card.name == "Grizzly Bears"))
      assert returned.counters == %{p1p1: 1}
      assert returned.controller == first
    end
  end

  describe "Sin, Spira's Punishment" do
    defp bury(s, p, name) do
      object = %Doppelgang.Object{
        id: s.next_id,
        card: Doppelgang.Card.get(name),
        owner: p,
        controller: p
      }

      s = State.update_player(s, p, &%{&1 | graveyard: [object | &1.graveyard]})
      %{s | next_id: s.next_id + 1}
    end

    defp sin_enters(graveyard) do
      {s, first, _} = start()
      s = Enum.reduce(graveyard, s, &bury(&2, first, &1))
      {sin, s} = give(s, first, "Sin, Spira's Punishment")
      s = s |> lands(first, "Swamp", 5) |> lands(first, "Forest", 1) |> lands(first, "Island", 1)
      s = s |> main(first) |> act!({:cast, sin}) |> pay() |> resolve() |> resolve()
      {s, first}
    end

    defp tokens(s), do: for(o <- s.battlefield, o.token, do: {o.card.name, o.tapped})

    test "copies a permanent card exiled at random, tapped" do
      {s, first} = sin_enters(["Lightning Bolt", "Grizzly Bears"])
      assert tokens(s) == [{"Grizzly Bears", true}]
      assert graveyard(s, first) == ["Lightning Bolt"]
    end

    test "repeats while the card exiled is a land, and stops when there's none left" do
      {s, first} = sin_enters(["Forest", "Forest"])
      assert tokens(s) == [{"Forest", true}, {"Forest", true}]
      assert graveyard(s, first) == []
    end

    test "with no permanent card, does nothing" do
      {s, first} = sin_enters(["Lightning Bolt"])
      assert tokens(s) == []
      assert graveyard(s, first) == ["Lightning Bolt"]
    end
  end

  describe "The Unagi of Kyoshi Island" do
    # The second player, on their turn, bolts the Unagi with four Grizzly Bears untapped.
    defp bolt_unagi do
      {s, first, second} = start()
      {unagi, s} = put(s, first, "The Unagi of Kyoshi Island")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(second, "Mountain", 1)
      s = Enum.reduce(1..4, s, fn _, s -> s |> put(second, "Grizzly Bears") |> elem(1) end)
      s = s |> pass_until(at(2, :main1)) |> cast(bolt, [{:permanent, unagi}]) |> resolve()
      {s, unagi, second}
    end

    test "ward—waterbend: tapping four artifacts or creatures pays {4}" do
      {s, unagi, second} = bolt_unagi()
      assert %{kind: :pay_unless, options: options} = decision(s)
      bears = for {:waterbend, id} <- options, do: id
      assert length(bears) == 4
      s = Enum.reduce(bears, s, &act!(&2, {:waterbend, &1}))
      assert Enum.all?(bears, &State.permanent(s, &1).tapped)
      s = resolve(s)
      assert State.permanent(s, unagi).damage == 3
      assert "Lightning Bolt" in graveyard(s, second)
    end

    test "declining counters the spell" do
      {s, unagi, _second} = bolt_unagi()
      s = s |> act!(:decline) |> resolve()
      assert State.permanent(s, unagi).damage == 0
    end

    test "an opponent's second card drawn in a turn draws you two" do
      {s, first, second} = start()
      {_unagi, s} = put(s, first, "The Unagi of Kyoshi Island")
      {opt, s} = give(s, second, "Opt")
      s = s |> lands(second, "Island", 1) |> pass_until(at(2, :main1))
      hand = length(State.hand(s, first))
      s = s |> cast(opt) |> resolve()
      s = if decision(s).kind == :scry, do: act!(s, hd(options(s))), else: s
      s = resolve(s)
      assert length(State.hand(s, first)) == hand + 2
    end
  end

  describe "Terra, Magical Adept" do
    # Resolves the stack, answering: targets `target`, says yes to each "may", orders
    # triggers as offered.
    defp settle(s, target) do
      cond do
        s.stack == [] and s.pending == nil ->
          s

        decision(s).kind == :target ->
          settle(act!(s, {:target, {:permanent, target}}), target)

        decision(s).kind == :may ->
          settle(act!(s, :yes), target)

        decision(s).kind == :order_triggers ->
          settle(act!(s, hd(options(s))), target)

        true ->
          settle(act!(s, :pass), target)
      end
    end

    defp tokens_named(s, name),
      do: Enum.filter(s.battlefield, &(&1.token and &1.card.name == name))

    test "Trance transforms it; chapter I copies an enchantment, with haste, until the end step" do
      {s, first, _} = start()
      {terra, s} = put(s, first, "Terra, Magical Adept")
      {arena, s} = put(s, first, "Phyrexian Arena")
      s = s |> lands(first, "Mountain", 3) |> lands(first, "Forest", 3) |> main(first)
      s = s |> act!({:activate, terra, 0}) |> pay()
      s = settle(s, arena)
      esper = Enum.find(s.battlefield, &(&1.card.name == "Esper Terra"))
      assert esper.counters == %{lore: 1}
      assert [copy] = tokens_named(s, "Phyrexian Arena")
      assert :haste in Doppelgang.Characteristics.keywords(s, copy)
      s = pass_until(s, &(&1.step == :end and &1.stack == [] and &1.pending == nil))
      s = s |> settle(arena)
      assert tokens_named(s, "Phyrexian Arena") == []
    end

    test "a copied Saga gets up to three more lore counters, triggering its chapters" do
      {s, first, second} = start()
      {esper, s} = put(s, first, "Esper Terra")
      {raid, s} = put(s, first, "Okiba Reckoner Raid", counters: %{lore: 1})
      s = s |> pass_until(at(1, :main1)) |> settle(raid)
      assert State.permanent(s, esper).counters == %{lore: 1}
      # The copy's chapters I and II (and the Raid's own II) drain; its chapter III exiles
      # it, and a token in exile ceases to exist (111.7).
      assert life(s, second) == 17
      assert tokens_named(s, "Okiba Reckoner Raid") == []
    end

    test "chapter IV adds ten mana and returns it front face up" do
      {s, first, _} = start()
      {_esper, s} = put(s, first, "Esper Terra", counters: %{lore: 3})
      s = s |> pass_until(at(1, :main1)) |> settle(nil)
      assert Enum.any?(s.battlefield, &(&1.card.name == "Terra, Magical Adept"))
      assert State.player(s, first).mana == %{W: 2, U: 2, B: 2, R: 2, G: 2}
    end
  end

  describe "Elesh Norn" do
    defp bolt_from_opponent(target, mountains) do
      {s, first, second} = start()
      {norn, s} = put(s, first, "Elesh Norn")
      {bears, s} = put(s, first, "Grizzly Bears")
      {bolt, s} = give(s, second, "Lightning Bolt")
      s = s |> lands(second, "Mountain", mountains)
      target = if target == :you, do: {:player, first}, else: {:permanent, bears}
      s = s |> pass_until(at(2, :main1)) |> cast(bolt, [target]) |> resolve()
      {s, norn, second}
    end

    test "a source an opponent controls damaging you: they lose 2 life unless they pay {1}" do
      {s, _norn, second} = bolt_from_opponent(:you, 1)
      assert life(s, second) == 18

      {s, _norn, second} = bolt_from_opponent(:permanent, 2)
      assert %{kind: :may, player: ^second} = decision(s)
      s = s |> act!(:yes) |> pay() |> resolve()
      assert life(s, second) == 20
    end

    test "its Saga incubates five times and transforms the Incubators, then wipes the rest" do
      {s, first, _} = start()
      {norn, s} = put(s, first, "Elesh Norn")
      s = Enum.reduce(1..3, s, fn _, s -> s |> put(first, "Grizzly Bears") |> elem(1) end)
      {arena, s} = put(s, first, "Phyrexian Arena")
      s = s |> lands(first, "Plains", 3) |> main(first) |> act!({:activate, norn, 0})
      s = pass_until_decided(s)
      s = resolve(s)
      s = if s.stack != [], do: resolve(s), else: s
      phyrexians = Enum.filter(s.battlefield, &(&1.card.name == "Phyrexian Token"))
      assert length(phyrexians) == 5
      assert Enum.all?(phyrexians, &(&1.counters == %{p1p1: 2}))
      assert graveyard(s, first) |> Enum.count(&(&1 == "Grizzly Bears")) == 3

      # Chapter III: the Arena goes; the Phyrexians and lands stay; Elesh Norn returns.
      etchings = Enum.find(s.battlefield, &(&1.card.name == "The Argent Etchings"))
      s = State.update_permanent(s, etchings.id, &%{&1 | counters: %{lore: 2}})
      s = s |> pass_until(at(3, :main1)) |> resolve()
      refute on_battlefield?(s, arena)
      assert Enum.count(s.battlefield, &(&1.card.name == "Phyrexian Token")) == 5
      assert Enum.any?(s.battlefield, &(&1.card.name == "Elesh Norn"))
    end

    # Pays for the activation, sacrificing what's offered.
    defp pass_until_decided(s) do
      case decision(s).kind do
        :sacrifice -> s |> act!(hd(options(s))) |> pass_until_decided()
        :pay -> s |> act!(hd(options(s))) |> pass_until_decided()
        _ -> s
      end
    end
  end
end
