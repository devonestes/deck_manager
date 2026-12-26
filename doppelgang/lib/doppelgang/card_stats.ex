defmodule Doppelgang.CardStats do
  @moduledoc """
  What drafts and games of an environment have shown, as numbers for the networks: of each card, at which pick it is
  usually gone, how decks did that drew it, drew it late, when behind or ahead, drew two of it, had it die, sat with it in
  hand; of decks, how many lands won; of opening hands, how hands like this one did; of plays, how often this kind won at
  this stage of a game. Collected by every training turn (`collect/2`, from `Doppelgang.WholeDeck.practice/4`), old turns
  fading, and kept beside the environment's champion networks. Before there is any, all of it is 0.

  Everything is centred: 0 is what is usual, and what was seen little stays near 0 (`@doubt`). A turn's networks learn
  before its games are counted, so nothing is learned from a number that knows the result.
  """

  @keep 0.7
  @doubt 20.0
  @of_cards [:taken_at, :drawn, :late, :behind, :ahead, :second, :died, :stuck, :mattered]
  # A share of games counts five times, so that 10 points of win rate are 0.5.
  @spread 5.0

  @doc """
  What is shown of `place` (an environment, or `{environment, _}`): `%{card name => %{#{Enum.map_join(@of_cards, ", ", &"#{&1}:")}}}`
  and what isn't of a card (`lands/2`, `hand/2`, `play/2`); `%{}` without any.
  """
  def get(nil), do: %{}
  def get({environment, _}), do: get(environment)

  def get(environment) do
    key = {__MODULE__, to_string(environment)}

    case :persistent_term.get(key, nil) do
      nil ->
        stats = environment |> load() |> numbers()
        :persistent_term.put(key, stats)
        stats

      stats ->
        stats
    end
  end

  @doc """
  In how many games (older turns fading) `name` was drawn at `place`, by whatever deck; 0.0 for a card nobody drew, nil
  where no games were counted at all.
  """
  def games(place, name) do
    case Map.get(get(place), :games) do
      nil -> nil
      games -> Map.get(games, name, 0.0)
    end
  end

  @doc "How decks with `n` lands did."
  def lands(place, n), do: Map.get(get(place), {:lands, n}, 0.0)

  @doc "How hands like this did (`like/1`)."
  def hand(place, kind), do: Map.get(get(place), {:hand, kind}, 0.0)

  @doc "How often this kind of play, at this stage of the game, was a winner's."
  def play(place, kind), do: Map.get(get(place), {:play, kind}, 0.0)

  @doc "What makes hands alike: lands, spells for one or two mana, for three, cards, going first."
  def like(%{lands: lands, cheap: cheap, threes: threes, cards: cards, first: first}),
    do: {min(lands, 6), min(cheap, 3), min(threes, 2), cards, first}

  @doc "The kind of a play: what the card is for, `nil` for doing nothing, and the stage of the game."
  def kind(traits, turn) do
    stage =
      cond do
        turn <= 6 -> :early
        turn <= 14 -> :middle
        true -> :late
      end

    what =
      cond do
        traits == nil -> :nothing
        traits.land -> :land
        traits.removal and not traits.creature -> :answer
        traits.counterspell -> :counter
        traits.creature and traits.mv <= 2 -> :small_creature
        traits.creature and traits.mv >= 5 -> :big_creature
        traits.creature -> :creature
        traits.trick -> :trick
        traits.equipment or traits.aura -> :worn
        traits.draws -> :cards
        true -> :other
      end

    {what, stage}
  end

  @doc "Where an environment's counts are kept."
  def file(environment, dir \\ nil),
    do: Path.join(dir || Doppelgang.TrainEnv.dir(environment, :draft), "card_stats.etf")

  @doc "The counts of a turn's `pods` added to `old` (`%{}` at first): `%{{card name or what else, what} => {times, sum}}`."
  def collect(old, pods) do
    old = Map.new(old, fn {key, {n, sum}} -> {key, {n * @keep, sum * @keep}} end)

    picks =
      for p <- pods, s <- p.seats, row <- s.rows do
        at = {{row.label, :taken_at}, row.pick / 7}
        if row.pick <= 4, do: [at, {{row.label, :mattered}, s.rate}], else: [at]
      end

    games =
      for p <- pods, g <- p.games, g.won != nil, {side, shown} <- Map.get(g, :shown, %{}) do
        won = if g.won == side, do: 1.0, else: 0.0

        cards =
          for {name, whats} <- shown.cards, what <- whats do
            # Stuck: how often it was still in hand when the game was lost.
            case what do
              :held when won == 0.0 -> {{name, :stuck}, 1.0}
              :used when won == 0.0 -> {{name, :stuck}, 0.0}
              what when what in [:held, :used] -> nil
              what -> {{name, what}, won}
            end
          end

        [
          {{:lands, shown.lands}, won}
          | if(shown.hand, do: [{{:hand, shown.hand}, won}], else: [])
        ] ++ Enum.reject(cards, &is_nil/1) ++ for(kind <- shown.plays, do: {{:play, kind}, won})
      end

    (picks ++ games)
    |> List.flatten()
    |> Enum.reduce(old, fn {key, x}, acc ->
      Map.update(acc, key, {1, x}, fn {n, sum} -> {n + 1, sum + x} end)
    end)
  end

  def save(counts, environment, dir \\ nil) do
    path = file(environment, dir)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, :erlang.term_to_binary(counts, [:compressed]))
    :persistent_term.put({__MODULE__, to_string(environment)}, numbers(counts))
    :ok
  end

  def load(environment, dir \\ nil) do
    path = file(environment, dir)
    if File.exists?(path), do: path |> File.read!() |> :erlang.binary_to_term(), else: %{}
  end

  @doc "The counts as centred numbers (`get/1`), what was seen little drawn towards 0."
  def numbers(counts) when counts == %{}, do: %{}

  def numbers(counts) do
    usual =
      counts
      |> Enum.group_by(fn {key, _} -> group(key) end, &elem(&1, 1))
      |> Map.new(fn {group, xs} ->
        {ns, sums} = Enum.unzip(xs)
        {group, Enum.sum(sums) / max(Enum.sum(ns), 1.0e-9)}
      end)

    centred =
      Map.new(counts, fn {key, {n, sum}} ->
        x = (sum / max(n, 1.0e-9) - usual[group(key)]) * n / (n + @doubt)
        {key, if(group(key) == :taken_at, do: x, else: @spread * x)}
      end)

    cards =
      for {{name, _}, _} <- counts, is_binary(name), uniq: true do
        {name, Map.new(@of_cards, &{&1, Map.get(centred, {name, &1}, 0.0)})}
      end

    # When the cards decks did best with were gone: the same for all, how much a strong card may be waited for.
    best =
      cards |> Enum.sort_by(fn {_, c} -> -c.drawn end) |> Enum.take(max(div(length(cards), 5), 1))

    strong = Enum.sum(for {_, c} <- best, do: c.taken_at) / max(length(best), 1)
    others = Map.reject(centred, fn {{name, _}, _} -> is_binary(name) end)

    games =
      for {{name, :drawn}, {n, _}} <- counts, is_binary(name), into: %{}, do: {name, n * 1.0}

    cards
    |> Map.new(fn {name, c} -> {name, Map.put(c, :strong_taken_at, strong)} end)
    |> Map.merge(others)
    |> Map.put(:games, games)
  end

  # What a number is compared with: the same thing of the other cards, hands, plays.
  defp group({name, what}) when is_binary(name), do: what
  defp group({what, _}), do: what
end
