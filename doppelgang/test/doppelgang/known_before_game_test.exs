defmodule Doppelgang.KnownBeforeGameTest do
  @moduledoc """
  These fail when something is known at a decision before the game and the network that decides isn't told: everything there is at a pick, when a
  deck is chosen and built, for its lands and for an opening hand is changed in turn (`Doppelgang.InputAudit.Before`), wherever it stands, and something
  that network reads has to change. Nobody has to add a new fact here: it is looked at from the day it is in the engine's own data.
  What fails belongs in `Doppelgang.CardRows`, or in the decision's `unread:` with a reason a person accepts.
  """
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, CardRows, Objects}
  alias Doppelgang.InputAudit.Before

  setup_all do
    %{decisions: Before.decisions(:trk)}
  end

  defp of(c, what), do: Enum.find(c.decisions, &(&1.what == what))
  defp missed(facts), do: for(f <- facts, not f.read, f.why == nil, do: f.path)

  for what <- [
        "pick",
        "which deck",
        "build",
        "how good a deck is",
        "lands",
        "what a card is worth",
        "mulligan"
      ] do
    test "#{what}: everything known is read, or said not to be with its reason", c do
      decision = of(c, unquote(what))
      facts = Before.facts(decision)
      assert missed(facts) == []
      assert Enum.any?(facts, & &1.read)

      # A reason is for something that is there and isn't read: it must not hide what comes later.
      for {path, why} <- decision.unread,
          not engine?(path),
          under = Enum.filter(facts, &List.starts_with?(&1.path, path)) do
        assert under != [], "#{inspect(path)} isn't there any more (#{why})"
        assert Enum.any?(under, &(not &1.read)), "#{inspect(path)} is read by now (#{why})"
      end
    end
  end

  # (What `Objects.unread/0` says of a game's state holds at its first decision, where most of it is still empty.)
  defp engine?([:view, field]), do: is_map_key(Objects.unread()[Doppelgang.State], field)
  defp engine?([:view, :hand, :each, _]), do: true
  defp engine?(_), do: false

  test "every decision before a game has a test here, play or draw too if it is ever asked", c do
    networks = c.decisions |> Enum.flat_map(& &1.networks) |> Enum.uniq()
    # A network that gets the part that reads cards decides something.
    for net <- ~w(picks timing worths building judge hands mana router choice)a,
        do: assert(net in networks)

    # All the engine asks before the first turn: a hand's network answers, or it is said that none does yet.
    decks = for l <- ["Forest", "Mountain"], do: List.duplicate(l, 40)

    for seed <- 1..4 do
      kinds = asked(Doppelgang.new(decks, seed: seed), [])
      assert :mulligan in kinds

      assert kinds -- [:mulligan, :bottom | Map.keys(Before.by_rule())] == []
    end
  end

  defp asked(s, kinds) do
    decision = Doppelgang.decision(s)

    if s.pending == nil or length(kinds) > 30 do
      Enum.uniq(kinds)
    else
      i = rem(:erlang.phash2({length(kinds), decision.player}), length(decision.options))
      {:ok, s} = Doppelgang.act(s, Enum.at(decision.options, i))
      asked(s, [decision.kind | kinds])
    end
  end

  # The rows of one group taken away from what a network reads, as if nobody had told it.
  defp without(decision, groups) do
    numbers = for g <- groups, do: Enum.find_index(CardRows.groups(), &(&1 == g))
    fn facts -> facts |> decision.rows.() |> cut(numbers) end
  end

  defp cut(blob, numbers) when is_binary(blob), do: kept(blob, numbers)
  defp cut(list, numbers) when is_list(list), do: Enum.map(list, &cut(&1, numbers))
  defp cut({shared, own}, numbers), do: {cut(shared, numbers), cut(own, numbers)}

  defp kept(<<>>, _numbers), do: <<>>

  defp kept(<<g, t, n::16-native, hash::32-native, rest::binary>>, numbers) do
    <<now::binary-size(4 * n), rest::binary>> = rest
    own = if g in numbers, do: <<>>, else: <<g, t, n::16-native, hash::32-native, now::binary>>
    own <> kept(rest, numbers)
  end

  test "each of them fails when an input is taken away", c do
    taken = [
      {"pick", [:this, :here, :seen], [:seat, :packs]},
      {"pick", [:seen], [:seat, :packs]},
      {"pick", [:mine, :this, :here, :seen], [:seat, :picks]},
      {"which deck", [:set], [:stats]},
      {"which deck", [:type], [:table, :types]},
      {"which deck", [:seen, :here], [:seat, :packs]},
      {"build", [:mine, :this], [:pool]},
      {"how good a deck is", [:deck], [:deck]},
      {"how good a deck is", [:type], [:stats]},
      {"lands", [:seat], [:first]},
      {"lands", [:mine], [:order]},
      {"what a card is worth", [:this], [:card]},
      {"what a card is worth", [:type], [:colours]},
      {"mulligan", [:seat], [:view]},
      {"mulligan", [:theirs], [:decks, :opponent_deck]},
      {"mulligan", [:left, :hand], [:view, :hand]}
    ]

    for {what, groups, of_what} <- taken do
      decision = of(c, what)
      missed = decision |> Before.facts(rows: without(decision, groups)) |> missed()

      assert Enum.any?(missed, &List.starts_with?(&1, of_what)),
             "#{what} without #{inspect(groups)} isn't noticed: #{inspect(missed)}"
    end
  end

  test "a fact that comes to be known later is missed until it is read", c do
    # As if a seat, a set and a hand each knew something more from tomorrow on.
    for {what, path} <- [
          {"pick", [:seat]},
          {"which deck", [:table]},
          {"build", []},
          {"mulligan", [:view]}
        ] do
      decision = of(c, what)

      facts =
        for {facts, i} <- Enum.with_index(decision.facts) do
          if path == [],
            do: Map.put(facts, :weather, i),
            else: update_in(facts, path, &Map.put(&1, :weather, i))
        end

      assert (path ++ [:weather]) in missed(Before.facts(%{decision | facts: facts}))
    end
  end

  test "no two cards of a pack, a deck or a hand that do different things are read as the same" do
    # (That no two cards of the engine are is in `Doppelgang.ObjectsTest`; here every row has the card's own part.)
    names = ["Giant Spectacle", "Swashbuckling"]
    assert names |> Enum.map(&Objects.card(Card.get(&1))) |> Enum.uniq() |> length() == 2
    about = CardRows.about(nil)

    for blobs <- [
          &[CardRows.deck([&1, "Forest"], about)],
          &elem(CardRows.pool([&1], [&1], about), 0),
          &CardRows.shuffle([&1, "Forest"], true),
          &[CardRows.theirs([&1], about)]
        ] do
      [one, other] = Enum.map(names, blobs)
      assert one != other
    end
  end
end
