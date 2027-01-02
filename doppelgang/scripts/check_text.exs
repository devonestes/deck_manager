# Which words of the cards leave no trace in how they are read.
#
#     cd doppelgang
#     mix run --no-start scripts/check_text.exs OUT.tsv [FILE-OR-GLOB ...]   # all cards: about half an hour on all cores
#     python3 scripts/check_text.py OUT.tsv            # the hits in groups, biggest first
#
# Every line of every card (of `priv/cards/*.txt` unless files are given) is read again with one
# thing changed: a word, a clause or a sentence left out, a number, colour, type, player or
# duration put in place of another. A changed text that reads exactly as the real one means that
# the parser ignored what was changed: "nontoken", "another", "if you do", "until end of turn".
# A changed text that can't be read says nothing. So the list has what is ignored, never what is
# understood in a wrong way.
#
# OUT.tsv: kind, what was changed (-> into what), line of text, names of the cards with that line.
defmodule CheckText do
  alias Doppelgang.Oracle

  # Words that say nothing by themselves.
  @filler ~w(a an the then also of to that is are be it its and as was were have has do so
             those this these in on at there they them their been being had still both own them)

  @swaps %{
    "one" => ~w(two three),
    "two" => ~w(three one),
    "three" => ~w(four two),
    "four" => ~w(five),
    "five" => ~w(six),
    "six" => ~w(seven),
    "seven" => ~w(eight),
    "ten" => ~w(nine),
    "white" => ~w(blue),
    "blue" => ~w(black),
    "black" => ~w(red),
    "red" => ~w(green),
    "green" => ~w(white),
    "colorless" => ~w(red),
    "multicolored" => ~w(colorless),
    "creature" => ~w(artifact permanent),
    "creatures" => ~w(artifacts permanents),
    "artifact" => ~w(enchantment creature),
    "artifacts" => ~w(enchantments creatures),
    "enchantment" => ~w(artifact),
    "enchantments" => ~w(artifacts),
    "land" => ~w(creature),
    "lands" => ~w(creatures),
    "permanent" => ~w(creature),
    "permanents" => ~w(creatures),
    "planeswalker" => ~w(land),
    "instant" => ~w(creature),
    "sorcery" => ~w(creature instant),
    "nonland" => ~w(noncreature),
    "noncreature" => ~w(nonland),
    "nonartifact" => ~w(nonblack),
    "nonblack" => ~w(nonartifact),
    "nontoken" => ~w(nonland nonblack),
    "token" => ~w(artifact),
    "opponent" => ~w(player),
    "opponents" => ~w(players),
    "player" => ~w(opponent),
    "players" => ~w(opponents),
    "your" => ["their", "an opponent's"],
    "their" => ~w(your),
    "controller" => ~w(owner),
    "owner" => ~w(controller),
    "each" => ~w(target a),
    "target" => ~w(each a),
    "another" => ~w(a),
    "any" => ~w(each),
    "all" => ~w(target),
    "greater" => ~w(less),
    "less" => ~w(greater),
    "more" => ~w(fewer),
    "fewer" => ~w(more),
    "power" => ~w(toughness),
    "toughness" => ~w(power),
    "graveyard" => ~w(hand library),
    "hand" => ~w(graveyard library),
    "library" => ~w(graveyard),
    "exile" => ~w(destroy),
    "attacks" => ~w(blocks),
    "blocks" => ~w(attacks),
    "attacking" => ~w(blocking),
    "blocking" => ~w(attacking),
    "tapped" => ~w(untapped),
    "untapped" => ~w(tapped),
    "upkeep" => ~w(draw\ step end\ step),
    "top" => ~w(bottom),
    "bottom" => ~w(top),
    "first" => ~w(second),
    "second" => ~w(first),
    "total" => ~w(greatest),
    "greatest" => ~w(total),
    "turn" => ~w(combat),
    "choose" => ~w(you\ may\ choose),
    "must" => ~w(may),
    "can't" => ~w(can),
    "flying" => ~w(trample),
    "random" => ~w(will),
    "main" => ~w(combat),
    "life" => ~w(energy),
    "before" => ~w(after),
    "after" => ~w(before),
    "once" => ~w(twice),
    "twice" => ~w(once),
    "sacrifice" => ~w(exile),
    "base" => ~w(greatest),
    "basic" => ~w(nonbasic snow),
    "discards" => ~w(mills),
    "until" => ~w(before),
    "end" => ~w(beginning)
  }

  @phrases [
    {"up to ", ""},
    {"you may ", "you "},
    {"You may ", ""},
    {"may ", ""},
    {" instead", ""},
    {"until end of turn", "until your next turn"},
    {"until your next turn", "until end of turn"},
    {"Until end of turn, ", "Until your next turn, "},
    {" until end of turn", ""},
    {"an opponent controls", "you control"},
    {"your opponents control", "you control"},
    {"you don't control", "you control"},
    {"you control", "an opponent controls"},
    {"you control", "each player controls"},
    {"an opponent", "you"},
    {"each opponent", "each player"},
    {"your graveyard", "a graveyard"},
    {"a graveyard", "your graveyard"},
    {"an opponent's", "your"},
    {"target player", "target opponent"},
    {"its owner's", "its controller's"},
    {"each upkeep", "your upkeep"},
    {"your upkeep", "each upkeep"},
    {"each end step", "your end step"},
    {"your end step", "each end step"},
    {"the end step", "your end step"},
    {"~", "another creature"},
    {" and ", " or "},
    {" or ", " and "},
    {"this turn", "this combat"},
    {"this turn", ""},
    {"for each", "if there is"},
    {"At the beginning of", "At the end of"},
    {"under your control", "under its owner's control"},
    {"under its owner's control", "under your control"},
    {"under their owners' control", "under your control"},
    {"if able", ""},
    {"unless", "if"},
    {"only ", ""},
    {"at random", ""},
    {"face down", ""},
    {" tapped", ""}
  ]

  # Words a part of a sentence begins with that says more about what stands before it.
  @starts ~w(with without that if unless until from under among during other for you in on at
             who whose while as where except instead rather only named chosen your of this equal
             to by before after beyond since named and or but)

  def run([out | globs]) do
    globs = if globs == [], do: ["priv/cards/*.txt", "priv/cards.txt"], else: globs
    cards = cards(globs)
    jobs = jobs(cards)
    IO.puts("#{length(cards)} cards, #{length(jobs)} different lines")
    file = File.open!(out, [:write, :utf8])

    jobs
    |> Task.async_stream(&check/1,
      # (Some changed texts take the grammar for ever.)
      timeout: 60_000,
      on_timeout: :kill_task,
      ordered: false,
      max_concurrency: System.schedulers_online()
    )
    |> Stream.with_index(1)
    |> Enum.each(fn
      {{:ok, {line, names, hits}}, i} ->
        if rem(i, 1000) == 0, do: IO.puts(i)
        for {kind, what} <- hits, do: IO.puts(file, Enum.join([kind, what, line, names], "\t"))

      {{:exit, _}, _} ->
        IO.puts("one line given up after a minute")
    end)

    File.close(file)
  end

  def cards(globs) do
    for glob <- globs,
        path <- Path.wildcard(glob),
        block <- path |> File.read!() |> String.split(~r/\n\s*\n/, trim: true),
        text =
          block
          |> String.split("\n")
          |> Enum.reject(&String.starts_with?(&1, "#"))
          |> Enum.join("\n")
          |> String.trim(),
        text != "",
        uniq: true,
        do: {text, Path.basename(path, ".txt")}
  end

  # A line common to several cards is checked once, in the first of them.
  defp jobs(cards) do
    rows =
      for {text, file} <- cards,
          {line, at} <- text |> String.split("\n") |> Enum.with_index(),
          at > 1,
          line != "//",
          plain = Regex.replace(~r/\s*\([^()]*\)/, line, ""),
          String.contains?(plain, " "),
          not header?(text, at) do
        name = text |> String.split("\n") |> hd() |> String.replace(~r/ \{.*$/, "")
        {String.replace(plain, name, "~"), {text, at, name, file}}
      end

    rows
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {line, [{text, at, name, _} | _] = all} ->
      {line, text, at, name, all |> Enum.map_join("; ", fn {_, _, n, f} -> "#{n} [#{f}]" end)}
    end)
  end

  # The name and type of the other face.
  defp header?(text, at) do
    lines = String.split(text, "\n")

    case Enum.find_index(lines, &(&1 == "//")) do
      nil -> false
      mid -> at in [mid + 1, mid + 2]
    end
  end

  defp check({line, text, at, name, names}) do
    real = Regex.replace(~r/\s*\([^()]*\)/, text |> String.split("\n") |> Enum.at(at), "")
    original = read(text)

    hits =
      if match?({:ok, _, _}, original) do
        for {kind, what, new} <- changes(real, name),
            new != real,
            read(put_line(text, at, new)) == original,
            uniq: true,
            do: {kind, what}
      else
        [{"unread", inspect(original, limit: 5) |> String.slice(0, 80)}]
      end

    {line, names, hits}
  end

  defp put_line(text, at, ""),
    do: text |> String.split("\n") |> List.delete_at(at) |> Enum.join("\n")

  defp put_line(text, at, new),
    do: text |> String.split("\n") |> List.replace_at(at, new) |> Enum.join("\n")

  defp read(text) do
    Oracle.parse(text)
  rescue
    _ -> :crash
  catch
    _, _ -> :crash
  end

  def changes(line, name) do
    # The name is one word, whatever it consists of.
    line = String.replace(line, name, "\u0001")

    back =
      &(&1
        |> String.replace(~r/  +/, " ")
        |> String.replace(" ,", ",")
        |> String.replace(" .", ".")
        |> String.trim()
        |> String.replace("\u0001", name))

    words = String.split(line, " ")
    n = length(words)
    # An ability word ("Landfall —") says nothing about the rules (207.2c).
    first = Enum.find_index(words, &(&1 == "—")) || -1

    dropped =
      for {word, i} <- Enum.with_index(words),
          bare = word |> String.downcase() |> String.replace(~r/[^a-z'0-9\/+{}-]/, ""),
          i > first and bare not in @filler and bare != "",
          do: {"word", bare, back.(keep_stop(List.delete_at(words, i), word, i))}

    swapped =
      for {word, i} <- Enum.with_index(words),
          [_, pre, core, post] <- [Regex.run(~r/^([^\w{]*)([\w'\/+-]+)(.*)$/u, word) || []],
          # "This creature" is the card itself, whatever it is.
          i == 0 or String.downcase(Enum.at(words, i - 1)) != "this" or core == "turn",
          to <- swaps(core),
          do:
            {"swap", "#{core} -> #{to}",
             back.(words |> List.replace_at(i, pre <> to <> post) |> Enum.join(" "))}

    phrases =
      for {from, to} <- @phrases, {at, len} <- :binary.matches(line, from) do
        new =
          binary_part(line, 0, at) <>
            to <> binary_part(line, at + len, byte_size(line) - at - len)

        {"phrase", "#{String.trim(from)} -> #{to}", back.(new)}
      end

    spans =
      for i <- 0..(n - 1),
          start = words |> Enum.at(i) |> String.downcase() |> String.replace(~r/[^a-z]/, ""),
          i > first and start in @starts,
          len <- 2..9,
          i + len <= n,
          span = Enum.slice(words, i, len),
          not Enum.any?(Enum.drop(span, -1), &String.ends_with?(&1, [".", ":"])) do
        rest = Enum.take(words, i) ++ Enum.drop(words, i + len)
        {"span", Enum.join(span, " "), back.(keep_stop(rest, List.last(span), i))}
      end

    sentences = Regex.split(~r/(?<=[.:;]) /, line)

    parts =
      if length(sentences) > 1,
        do:
          for(
            {s, i} <- Enum.with_index(sentences),
            do: {"sentence", s, back.(sentences |> List.delete_at(i) |> Enum.join(" "))}
          ),
        else: []

    clauses = Regex.split(~r/(?<=,) | (?=and |or |then )/, line)

    clauses =
      if length(clauses) > 1,
        do:
          for(
            {s, i} <- Enum.with_index(clauses),
            do: {"clause", s, back.(keep_stop(List.delete_at(clauses, i), s, i))}
          ),
        else: []

    dropped ++ swapped ++ phrases ++ spans ++ parts ++ clauses
  end

  # "Draw a card tapped." without its last word still ends with a full stop.
  defp keep_stop(words, gone, i) do
    stop = Regex.run(~r/[.,:;"]+$/, gone)

    if stop && i > 0 && i <= length(words),
      do:
        words
        |> List.update_at(i - 1, &(String.trim_trailing(&1, ",") <> hd(stop)))
        |> Enum.join(" "),
      else: Enum.join(words, " ")
  end

  defp swaps(core) do
    low = String.downcase(core)

    cond do
      tos = @swaps[low] ->
        if low == core, do: tos, else: Enum.map(tos, &String.capitalize/1)

      Regex.match?(~r/^\d+$/, core) ->
        ["#{String.to_integer(core) + 1}"]

      match = Regex.run(~r/^([+-]?)(\d+)\/([+-]?)(\d+)$/, core) ->
        [_, a, p, b, t] = match
        ["#{a}#{String.to_integer(p) + 1}/#{b}#{t}", "#{a}#{p}/#{b}#{String.to_integer(t) + 1}"]

      true ->
        []
    end
  end
end

CheckText.run(System.argv())
