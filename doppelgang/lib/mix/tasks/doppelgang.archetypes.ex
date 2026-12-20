defmodule Mix.Tasks.Doppelgang.Archetypes do
  @shortdoc "Finds a cube's draft archetypes (colour pair, themes, game plan) and the cards that fit"
  @moduledoc """
      mix doppelgang.archetypes on_a_stick
      mix doppelgang.archetypes pauper --cards 12
      mix doppelgang.archetypes fdn
      mix doppelgang.archetypes on_a_stick --check

  Per colour pair: its top themes (`Doppelgang.Archetypes`), its game plan, and the cards
  that fit best, as `name fit (theme+plan) reason`.

  `--found DIR` compares the archetype set the identification stage found (`DIR/model.etf`,
  usually `data/train/<cube>/identify/champion`) with the same file: an owner's deck is found
  when an archetype has exactly its colours and at least half of its listed cards have their
  best-fitting archetype among those with its colours; it prints where each listed card landed.

  `--check` compares the result with `priv/archetypes/<cube>.txt`, a description of what the
  archetypes should be. Blocks are separated by a blank line, `#` starts a comment, and each
  block has these lines (all optional but `pair`):

      pair: WU
      themes: etb instant_speed
      plan: tempo 0.7 control
      cards: Twining Twins; Faerie Mastermind

  `themes` are theme names, best first; `plan` the game plans the pair should be (with an
  optional share); `cards` the cards that belong to the pair. It prints, per pair, whether the
  top theme and the top plan match and how many of the wanted themes are in the top four, and
  each card's rank among the pair's cards and its best pair.
  """

  use Mix.Task

  alias Doppelgang.{Archetypes, Cube, Environment}

  @impl true
  def run(args) do
    {opts, [name | _], _} =
      OptionParser.parse(args, strict: [cards: :integer, check: :boolean, found: :string])

    Mix.Task.run("app.config")
    Application.ensure_all_started(:doppelgang)

    if opts[:found] do
      found(name, opts[:found])
    else
      result = name |> cards() |> Archetypes.analyse()
      if opts[:check], do: check(name, result), else: print(result, Keyword.get(opts, :cards, 12))
    end
  end

  # A cube's playable cards, or a retail set's (`mix doppelgang.archetypes fdn`).
  defp cards(name) do
    case Environment.parse(name) do
      {:ok, env} ->
        if Environment.kind(env) == :set,
          do: env |> Environment.set() |> Environment.cards(),
          else: Cube.cards(env)

      :error ->
        name |> Cube.parse!() |> Cube.cards()
    end
  end

  defp print(result, count) do
    for pair <- Archetypes.pairs() do
      %{themes: themes, plan: plan, fits: fits} = result[pair]
      IO.puts("== #{label(pair)}")

      IO.puts(
        "themes: " <> Enum.map_join(Enum.take(themes, 4), ", ", fn {t, s} -> "#{t} #{s}" end)
      )

      IO.puts("plan: " <> Enum.map_join(Enum.take(plan, 3), ", ", fn {p, s} -> "#{p} #{s}" end))

      for {card, fit, t, p, why} <- Enum.take(fits, count) do
        IO.puts("  #{card} #{fit} (#{t}+#{p}) #{why}")
      end
    end
  end

  defp label({a, b}), do: "#{a}#{b}"

  defp check(name, result) do
    file = Path.join(["priv", "archetypes", "#{name}.txt"])

    blocks =
      file
      |> File.read!()
      |> String.split(~r/\n\s*\n/)
      |> Enum.map(&parse_block/1)
      |> Enum.reject(&(&1 == %{}))

    ranks = ranks(result)

    {theme_hits, plan_hits} =
      for block <- blocks, reduce: {{0, 0}, {0, 0}} do
        {th, pl} ->
          pair = block.pair
          %{themes: themes, plan: plan} = result[pair]
          top = themes |> Enum.take(4) |> Enum.map(&elem(&1, 0))
          want_t = Map.get(block, :themes, [])
          want_p = Map.get(block, :plan, [])

          {th_ok, th_text} = theme_line(top, want_t)
          {pl_ok, pl_text} = plan_line(plan, want_p)
          IO.puts("#{label(pair)} themes #{th_text}; plan #{pl_text}")

          for card <- Map.get(block, :cards, []) do
            IO.puts("    #{card}: #{rank_text(ranks, pair, card)}")
          end

          {tally(th, th_ok), tally(pl, pl_ok)}
      end

    IO.puts("top theme matches #{fmt(theme_hits)}, plans #{fmt(plan_hits)}")
  end

  defp found(name, dir) do
    model = Doppelgang.ArchetypeModel.load(Path.join(dir, "model.etf"))
    blocks = name |> owner_blocks()
    names = Enum.flat_map(blocks, &Map.get(&1, :cards, []))
    fits = Doppelgang.ArchetypeModel.fits(model, names)
    arch = List.to_tuple(model.archetypes)
    letters = fn a -> a.pair |> String.graphemes() |> Enum.sort() end

    results =
      for block <- blocks do
        {a, b} = block.pair
        want = Enum.sort([Atom.to_string(a), Atom.to_string(b)])
        same = for x <- model.archetypes, letters.(x) == want, do: x.id
        cards = Map.get(block, :cards, [])

        landed =
          for c <- cards do
            case fits[c] do
              nil ->
                {c, nil}

              f ->
                {_, j} = f |> Enum.with_index() |> Enum.max()
                {c, elem(arch, j)}
            end
          end

        hits = Enum.count(landed, fn {_, x} -> x != nil and x.id in same end)
        ok? = same != [] and (cards == [] or hits * 2 >= length(cards))

        IO.puts(
          "#{label(block.pair)}: #{if ok?, do: "FOUND", else: "missing"} (#{length(same)} archetypes with these colours, #{hits}/#{length(cards)} cards land in them)"
        )

        for {c, x} <- landed do
          where = if x, do: "##{Map.get(x, :uid, x.id)} #{x.name} [#{x.pair}]", else: "unreadable"
          IO.puts("    #{c}: #{where}")
        end

        ok?
      end

    IO.puts("found #{Enum.count(results, & &1)} of #{length(results)} of the owner's decks")
  end

  defp owner_blocks(name) do
    ["priv", "archetypes", "#{name}.txt"]
    |> Path.join()
    |> File.read!()
    |> String.split(~r/\n\s*\n/)
    |> Enum.map(&parse_block/1)
    |> Enum.reject(&(&1 == %{}))
  end

  defp tally(acc, :skip), do: acc
  defp tally({ok, n}, true), do: {ok + 1, n + 1}
  defp tally({ok, n}, false), do: {ok, n + 1}
  defp fmt({ok, n}), do: "#{ok}/#{n}"

  defp theme_line(_, []), do: {:skip, "-"}

  defp theme_line(top, want) do
    ok? = hd(top) in want
    hits = Enum.count(want, &(&1 in top))

    {ok?,
     "#{if ok?, do: "OK", else: "MISS"} (top #{hd(top)}; want #{Enum.join(want, "|")}; #{hits}/#{length(want)} in top 4)"}
  end

  defp plan_line(_, []), do: {:skip, "-"}

  defp plan_line(plan, want) do
    {top, share} = hd(plan)
    wanted = Enum.map(want, &elem(&1, 0))
    ok? = top in wanted

    shares =
      for {p, s} <- want, s != nil, do: "#{p} wants #{s} has #{Keyword.get(plan, p, 0.0)}"

    {ok?,
     "#{if ok?, do: "OK", else: "MISS"} (#{top} #{share}#{if shares != [], do: "; " <> Enum.join(shares, ", ")})"}
  end

  # card => %{pair => rank (1 is best)}
  defp ranks(result) do
    for {pair, %{fits: fits}} <- result,
        {{name, _, _, _, _}, i} <- Enum.with_index(fits, 1),
        reduce: %{} do
      acc ->
        Map.update(acc, name, %{pair => {i, length(fits)}}, &Map.put(&1, pair, {i, length(fits)}))
    end
  end

  defp rank_text(ranks, pair, card) do
    case ranks[card] do
      nil ->
        "not in the cube or fits nowhere"

      by_pair ->
        {best, {bi, _}} = Enum.min_by(by_pair, fn {_, {i, _}} -> i end)

        here =
          case by_pair[pair] do
            nil -> "unranked"
            {i, n} -> "#{i}/#{n}"
          end

        "rank #{here}; best pair #{label(best)} (#{bi})"
    end
  end

  defp parse_block(text) do
    for line <- String.split(text, "\n"),
        line = String.trim(line),
        line != "" and not String.starts_with?(line, "#"),
        [key, value] = String.split(line, ":", parts: 2),
        into: %{} do
      value = String.trim(value)

      case key do
        "pair" -> {:pair, pair(value)}
        "themes" -> {:themes, Enum.map(String.split(value), &theme/1)}
        "plan" -> {:plan, plan(String.split(value))}
        "cards" -> {:cards, value |> String.split(";") |> Enum.map(&String.trim/1)}
      end
    end
  end

  defp pair(value) do
    [a, b] = value |> String.graphemes() |> Enum.map(&colour/1)
    Enum.find(Archetypes.pairs(), &(&1 == {a, b} or &1 == {b, a}))
  end

  defp colour(letter),
    do:
      Enum.find([:W, :U, :B, :R, :G], &(Atom.to_string(&1) == letter)) ||
        raise("no colour #{letter}")

  defp theme(word),
    do: Enum.find(Archetypes.themes(), &(Atom.to_string(&1) == word)) || raise("no theme #{word}")

  defp plan([]), do: []

  defp plan([word, share | rest]) when binary_part(share, 0, 1) in ~w(0 1) do
    [{plan_name(word), elem(Float.parse(share), 0)} | plan(rest)]
  end

  defp plan([word | rest]), do: [{plan_name(word), nil} | plan(rest)]

  defp plan_name(word),
    do: Enum.find(Archetypes.plans(), &(Atom.to_string(&1) == word)) || raise("no plan #{word}")
end
