defmodule Doppelgang.TypeTable do
  @moduledoc """
  What the deck types of an environment look like NOW, for the draft router and for sending a deck to its type
  (`Doppelgang.DraftRouter`, `Doppelgang.DeckNets.route/2`): which cards their decks play.

  The identify stage's first description comes from decks of untrained bots, and knows neither the types added since
  (`Doppelgang.DeckSet.pairs/2`) nor that most of its own were set aside. So the table is made
  again from the decks the types build: `add/3` counts them, older ones fading, `table/3` turns the counts into
  the form of `Doppelgang.ArchetypeLean.table/2`, and `refresh/4` puts it in the index of every stage: whenever the types
  change, in every turn of `Doppelgang.DeckImprove` and at the end of `Doppelgang.TrainCycle`. Only
  types that are drafted are in it, all of them equally likely before a card is seen: how often a deck was
  drafted is no reason to draft it again.

  Two decks of the same colours differ in it by the cards one plays more than the other, which is what tells
  a seat of these colours which of them it is heading for.
  """

  alias Doppelgang.{Card, DeckNets, DeckSet, DraftRouter, Environment}

  @clamp 2.0
  # Decks' worth of doubt about how often a type plays a card.
  @doubt 4.0
  # How often a card nobody has played yet is taken to be played by the types that can.
  @unseen 0.02
  # What is left of the counts of before when new ones come.
  @fade 0.5

  @doc "`counts` (`%{id => %{n: decks, cards: %{name => decks with it}}}`) with `decks` (`[{id, names}]`) added, what was there fading."
  def add(counts, decks, fade \\ @fade) do
    old =
      Map.new(counts || %{}, fn {id, c} ->
        {id, %{n: c.n * fade, cards: Map.new(c.cards, fn {name, x} -> {name, x * fade} end)}}
      end)

    Enum.reduce(decks, old, fn {id, names}, acc ->
      was = Map.get(acc, id, %{n: 0.0, cards: %{}})

      cards =
        names
        |> Enum.uniq()
        |> Enum.reduce(was.cards, &Map.update(&2, &1, 1.0, fn x -> x + 1.0 end))

      Map.put(acc, id, %{n: was.n + 1.0, cards: cards})
    end)
  end

  @doc """
  The table of the types `types` (`[%{id:, colours:, strength:}]`, in the order of their indexes) for the cards `names`
  by `counts` (`add/3`). Basic lands say nothing beyond the colours and are left out.
  """
  def table(types, counts, names) do
    k = length(types)
    prior = List.duplicate(1.0 / max(k, 1), k)

    fit =
      for name <- Enum.uniq(names),
          Card.card?(name),
          card = Card.get(name),
          not basic?(card),
          into: %{} do
        colours = if Card.land?(card), do: Card.land_colours(card), else: Card.colours(card)

        seen =
          for t <- types do
            c = Map.get(counts, t.id, %{n: 0.0, cards: %{}})
            can? = t.colours == [] or colours -- t.colours == []
            {can?, Map.get(c.cards, name, 0.0), c.n}
          end

        able = for {true, x, n} <- seen, n > 0, do: x / n
        usual = if(able == [], do: 0.0, else: Enum.sum(able) / length(able)) + @unseen

        rates =
          for {can?, x, n} <- seen,
              do: (x + @doubt * if(can?, do: usual, else: @unseen * @unseen)) / (n + @doubt)

        total = Enum.sum(rates)
        {name, Enum.map(rates, &(&1 / total))}
      end

    lift =
      Map.new(fit, fn {name, f} ->
        {name,
         Enum.zip_with(f, prior, fn p, q ->
           :math.log((p + 1.0e-4) / (q + 1.0e-4)) |> max(-@clamp) |> min(@clamp)
         end)}
      end)

    strength = Enum.map(types, &(Map.get(&1, :strength) || 0.0))
    middle = Enum.sum(strength) / max(k, 1)

    %{k: k, prior: prior, fit: fit, lift: lift, strength: Enum.map(strength, &(&1 - middle))}
    |> DraftRouter.prepare()
  end

  defp basic?(card), do: :basic in card.supertypes

  @doc """
  Makes the index of every stage folder of `dirs` (`%{stage => champion folder}`) say what the types of `env` look like:
  those a deck is sent to by its colours, `live/1`, and no others. `decks` (`[{id, names}]`) are added to those counted
  before; until then a type is taken to be what the index said of it (an identify stage's description, which may
  come from people's decks), or else to play what its colours can. `won` is `%{id => win rate}`. To be called whenever decks were built or the types changed:
  nothing else tells the router of either. Returns the index; nil where there are no types yet.
  """
  def refresh(env, dirs, decks \\ [], won \\ %{}) do
    was = read(dirs.play)

    case live(dirs) do
      [] ->
        nil

      types ->
        ids = Enum.map(types, & &1.id)
        # (Nothing new: nothing fades.)
        fade = if decks == [], do: 1.0, else: @fade
        counts = was |> Map.get(:counts) |> add(decks, fade) |> Map.take(ids)

        # What was only said of a type is kept apart from what was counted, and is gone once its decks are.
        said = (was[:said] || described(was)) |> Map.take(ids) |> Map.drop(Map.keys(counts))
        won = Map.merge(Map.get(was, :won, %{}), won) |> Map.take(ids)
        types = for t <- types, do: Map.put(t, :strength, Map.get(won, t.id, 0.5) - 0.5)
        names = env |> Environment.source() |> Environment.cards() |> Enum.map(& &1.name)

        index = %{
          table: table(types, Map.merge(said, counts), names),
          ids: types |> Enum.with_index() |> Map.new(fn {t, i} -> {i, t.id} end),
          labels: Map.merge(Map.get(was, :labels, %{}), Map.new(types, &{&1.id, &1.label})),
          colours: Map.merge(Map.get(was, :colours, %{}), Map.new(types, &{&1.id, &1.colours})),
          counts: counts,
          said: said,
          won: won
        }

        for {_, dir} <- dirs, do: write(dir, index)
        index
    end
  end

  @doc "The types decks are sent to by their colours, as the entries in `dirs` say: `[%{id:, label:, colours:}]`."
  def live(dirs) do
    base = DeckNets.dir(dirs.play)
    labels = dirs.play |> read() |> Map.get(:labels, %{})

    for id <- DeckSet.ids(dirs.play),
        %{colours: [_ | _] = colours} = meta <- [DeckNets.meta(base, id)] do
      %{id: id, colours: colours, label: meta[:label] || labels[id] || id}
    end
  end

  @doc "Whether the index of every stage of `dirs` knows exactly the types there are."
  def current?(dirs) do
    ids = dirs |> live() |> Enum.map(& &1.id)

    Enum.all?(dirs, fn {_, dir} ->
      dir |> read() |> Map.get(:ids, %{}) |> Map.values() |> Enum.sort() == ids
    end)
  end

  # What an index without counts said of its types, as so many decks. A card a type plays no more than others do is
  # taken to be in one deck of ten.
  @described 4.0
  defp described(%{table: %{lift: lift}, ids: ids}) do
    Map.new(ids, fn {i, id} ->
      cards =
        for {name, lifts} <- lift,
            x = Enum.at(lifts, i),
            into: %{},
            do: {name, @described * min(0.1 * :math.exp(x), 1.0)}

      {id, %{n: @described, cards: cards}}
    end)
  end

  defp described(_), do: %{}

  defp write(dir, index) do
    base = DeckNets.dir(dir)
    file = Path.join(base, "index.etf")
    File.mkdir_p!(base)
    File.write!(file <> ".new", :erlang.term_to_binary(index))
    File.rename!(file <> ".new", file)
    DeckNets.invalidate(base)
  end

  @doc "The index in champion folder `dir`, `%{}` without one."
  def read(dir) do
    file = Path.join(DeckNets.dir(dir), "index.etf")
    if File.exists?(file), do: file |> File.read!() |> :erlang.binary_to_term(), else: %{}
  end
end
