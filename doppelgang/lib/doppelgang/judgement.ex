defmodule Doppelgang.Judgement do
  @moduledoc """
  Which of the decks a pool could be is the better one: a type's deck judge (`Doppelgang.DeckModel`) weighed against
  what else its games show (`strength/3`).

  A deck judge learns from whole decks and their results, and between decks that differ in a land or in one card its
  word is mostly chance: the same type played 15 lands after one turn and 18 after the next. Other evidence says more of
  such differences: what the luck of the draw did to games shows what mana is worth (`Doppelgang.ManaFit`), and the cards
  players saw show what each card is worth (`Doppelgang.SeenFit`). So a deck is as strong as

      trust * the judge's word + (1 - trust) * (mana + weight * cards)

  and the two numbers are learned (`weigh/5`) from all types' games of a turn, with the judges and the card values as they
  were before those games: a judge that shows it knows more is believed more. They are kept with the judge (`blend`), as
  is what mana is worth to its type (`mana`); a judge without them has the only word.
  """

  alias Doppelgang.{Card, Companion, DeckModel, Environment, ManaFit}

  # Spells of a usual deck: what the mean card is worth counts so many times.
  @spells 23
  # What earlier turns showed counts so much less each turn.
  @keep 0.7
  # The judge is never without a word.
  @least 0.05

  @doc "A deck's strength (names; `left_out`: the pool's other spells) by `judge` and what is kept with it, in log-odds."
  def strength(judge, deck, left_out \\ [])

  def strength(%{blend: %{} = blend, mana: %{} = mana} = judge, deck, left_out) do
    said = DeckModel.strength(judge, deck, left_out)
    blended(blend, said, ManaFit.value(mana, deck), cards(deck, judge[:ratings]))
  end

  def strength(judge, deck, left_out), do: DeckModel.strength(judge, deck, left_out)

  @doc "As `strength/3` without the mana, which takes long to work out: for a first look at many decks of one kind."
  def glance(%{blend: %{} = blend} = judge, deck, left_out),
    do:
      blended(
        blend,
        DeckModel.strength(judge, deck, left_out),
        0.0,
        cards(deck, judge[:ratings])
      )

  def glance(judge, deck, left_out), do: DeckModel.strength(judge, deck, left_out)

  @doc "Whether `judge` can say what mana is worth to a deck of a kind it has never seen."
  def knows_mana?(judge), do: match?(%{blend: %{}, mana: %{}}, judge)

  defp blended(blend, said, mana, cards),
    do: blend.trust * said + (1.0 - blend.trust) * (mana + blend.weight * cards)

  @doc "What the cards of `deck` (names) are worth by `ratings`, in log-odds; a card without a rating is worth the others' mean."
  def cards(deck, ratings) do
    worths =
      for name <- Companion.starting(deck),
          worth = (ratings || %{})[name],
          not Card.land?(Card.get(name)),
          do: worth

    if worths == [],
      do: 0.0,
      else: @spells * Enum.sum(worths) / length(worths) / Environment.network_scale()
  end

  @doc """
  What each type should make of cards it has no value for, by `ratings` (`%{type => %{name => rating}}`): as much more or
  less than its own middling card as types that play the card make of it than of theirs. `%{type => %{name => rating}}`.
  A third colour is worth it or not by such cards.
  """
  def abroad(ratings) do
    middle =
      Map.new(ratings, fn {id, own} ->
        {id, Enum.sum(Map.values(own)) / max(map_size(own), 1)}
      end)

    over =
      for({id, own} <- ratings, {name, x} <- own, do: {name, x - middle[id]})
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Map.new(fn {name, xs} -> {name, Enum.sum(xs) / length(xs)} end)

    Map.new(ratings, fn {id, own} ->
      {id,
       for({name, x} <- over, not Map.has_key?(own, name), into: %{}, do: {name, middle[id] + x})}
    end)
  end

  @doc """
  The blend after practice games (`Doppelgang.WholeDeck.practice/5`), going on from `blend` (nil at first): `judges`
  (`%{type => judge}`, with their card values) and `mana` (`%{type => Doppelgang.ManaFit}`). Neither judges nor card
  values may have learned from these games. Options: `:workers`.
  """
  def weigh(blend, judges, mana, games, opts \\ []) do
    games = for g <- games, g.won in [0, 1], Enum.all?(g.ids, &judges[&1]), do: g

    # Few tasks, each with one type's networks: what a task reads is copied into it.
    workers = Keyword.get(opts, :workers, 1)

    table =
      games
      |> Enum.flat_map(&Enum.zip(&1.ids, &1.decks))
      |> Enum.uniq()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.map(fn {id, decks} -> {id, judges[id], mana[id], decks} end)
      |> Task.async_stream(
        fn {id, judge, mana, decks} ->
          for deck <- decks do
            {{id, deck},
             {DeckModel.strength(judge, deck), ManaFit.value(mana, deck),
              cards(deck, judge[:ratings])}}
          end
        end,
        max_concurrency: workers,
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, rows} -> rows end)
      |> Map.new()

    blend(
      blend,
      for g <- games do
        [first, second] = g.ids
        [a, b] = Enum.zip(g.ids, g.decks)
        {{sa, ma, ca}, {sb, mb, cb}} = {table[a], table[b]}
        %{levels: {first, second}, said: sa - sb, mana: ma - mb, cards: ca - cb, won: g.won}
      end
    )
  end

  @doc """
  As `weigh/5`, of games `%{levels: {a, b}, said: d, mana: d, cards: d, won: 0 | 1}`: both types, and by how much the first
  deck is better by the judges' word, its mana and its cards.
  """
  def blend(blend, games) when length(games) < 200, do: blend

  def blend(blend, games) do
    blend = blend || %{trust: 0.0, weight: 0.0, known: {0.0, 0.0}}
    {sure_weight, sure_trust} = blend.known

    {weight, sure_weight} =
      pull(games, & &1.cards, & &1.mana, {blend.weight, sure_weight * @keep})

    rest = fn g -> g.mana + weight * g.cards end

    {trust, sure_trust} =
      pull(games, &(&1.said - rest.(&1)), rest, {blend.trust, sure_trust * @keep})

    %{
      trust: trust |> max(@least) |> min(1.0),
      weight: max(weight, 0.0),
      known: {sure_weight, sure_trust}
    }
  end

  # The number `c` in `sigmoid(play + levels + offset + c * x)`, starting from and pulled to what it was by how much
  # that rests on; and how much it rests on now. Newton's method, the levels of the types beside it.
  defp pull(games, x, offset, {start, known}) do
    types = games |> Enum.flat_map(&Tuple.to_list(&1.levels)) |> Enum.uniq() |> Enum.sort()

    rows =
      for %{levels: {a, b}} = g <- games do
        [x.(g), 1.0 | for(t <- types, do: flag(t == a) - flag(t == b))]
      end

    f64 = &Nx.tensor(&1, type: :f64)
    {m, off} = {f64.(rows), f64.(Enum.map(games, offset))}
    y = f64.(for g <- games, do: flag(g.won == 0))
    from = f64.([start, 0.0 | List.duplicate(0.0, length(types))])
    ridge = f64.([known + 1.0, 1.0e-3 | List.duplicate(1.0, length(types))])
    mt = Nx.transpose(m)

    {d, h} =
      Enum.reduce(1..6, {from, nil}, fn _, {d, _} ->
        p = Nx.sigmoid(Nx.add(off, Nx.dot(m, d)))
        w = Nx.multiply(p, Nx.subtract(1.0, p))
        h = Nx.add(Nx.dot(mt, Nx.multiply(m, Nx.new_axis(w, 1))), Nx.make_diagonal(ridge))
        back = Nx.multiply(ridge, Nx.subtract(d, from))
        {Nx.add(d, Nx.LinAlg.solve(h, Nx.subtract(Nx.dot(mt, Nx.subtract(y, p)), back))), h}
      end)

    {Nx.to_number(d[0]), 1.0 / Nx.to_number(Nx.LinAlg.invert(h)[0][0])}
  end

  defp flag(true), do: 1.0
  defp flag(false), do: 0.0
end
