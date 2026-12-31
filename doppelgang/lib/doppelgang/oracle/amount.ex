defmodule Doppelgang.Oracle.Amount do
  @moduledoc """
  Amounts wherever a number may stand (107.3): "you gain life equal to <amount>", "deals 2
  damage to any target for each <count>", "a number of +1/+1 counters equal to <amount>", "for
  each <count>, create a Treasure token". X may stand wherever a number may, so a sentence that
  says an amount is the same sentence with X and "where X is <amount>" (`as_x/1`), and the
  grammar of each verb needs to know of X only.

  The amount itself (`parse/1`) is what `Doppelgang.Oracle.Quantity` reads, and besides, of
  something the text has spoken of:

      amount   := ... | whose measure | measure "of" what | amount of a player's
      measure  := "power" | "toughness" | "mana value"
      whose    := "its" | "~'s" | "that creature's" | "the sacrificed creature's" | "the
                  exiled card's" | "enchanted creature's" | "target creature's" ...

  `parse/1` leaves who that is open: `{:measure, measure, {:said, who}}` and `{:as_player,
  {:said, who}, amount}`; `resolve/2` settles it once the parser knows what "it" and "that
  player" are where it's said. The terms `Doppelgang.Resolution` works out:

    * `{:measure, :power | :toughness | :mana_value, of}`: of `:source`, `:subject` (what
      triggered the ability), `:attached` (what the source is attached to), a target's index, or
      what the spell or ability `:sacrificed` (as it resolves or as a cost), `:exiled`,
      `:revealed`, `:discarded`, `:returned` or `:milled`: as it is, or as it last
      existed (608.2h)
    * `{:as_player, who, amount}`: the amount as it is for that player: "the number of cards in
      that player's hand" is what "the number of cards in your hand" is to them
    * `{:total_this_way, :damage | :life_lost | :life_gained}`: how much this spell or ability
      did so far
  """

  alias Doppelgang.Oracle.{Lexer, Quantity, Words}

  @measures %{"power" => :power, "toughness" => :toughness, "mana value" => :mana_value}
  @measure "(power|toughness|mana value)"
  @thing "(?:creature|card|permanent|artifact|enchantment|land|planeswalker|token|spell|commander|Aura|Equipment|Vehicle)"
  @done "(sacrificed|exiled|revealed|discarded|returned|milled)"
  @done_atoms %{
    "sacrificed" => :sacrificed,
    "exiled" => :exiled,
    "revealed" => :revealed,
    "discarded" => :discarded,
    "returned" => :returned,
    "milled" => :milled
  }
  @number_word "(an?|one|two|three|four|five|six|seven|eight|nine|ten|\\d+)"
  @numbers Words.numbers()

  ## Sentences

  @doc """
  The ways to say `sentence` with X in place of an amount it says: `{sentence, amount, after?}`
  each, `amount` as `parse/1` gives it, `after?` whether the amount is said after everything
  else ("it" is then what the sentence spoke of last, else what it spoke of before).
  """
  @spec as_x(String.t()) :: [{String.t(), term(), boolean()}]
  def as_x(sentence),
    do: for_controllers(sentence) ++ equal_to(sentence) ++ for_each(sentence)

  # "For each creature destroyed this way, its controller creates a token": each player as many as
  # there were of theirs.
  defp for_controllers(sentence) do
    with [_, count, effect] <-
           Regex.run(
             ~r/^for each (.+ this way), its controller (?!may )(.+)$/,
             sentence
           ),
         {:ok, {:done_this_way, done, filters}} <- Quantity.done(count),
         [{said, n}] <- times_x("each player " <> effect) do
      amount = {:as_player, {:said, :each_player}, {:done_this_way, done, [:theirs | filters]}}
      [{said, times(n, amount), true}]
    else
      _ -> []
    end
  end

  defp equal_to(sentence) do
    for {at, len} <- positions(sentence, ~r/ equal to /),
        head = binary_part(sentence, 0, at),
        tail = binary_part(sentence, at + len, byte_size(sentence) - at - len),
        not (tail =~ ~r/ equal to /),
        {:ok, amount, rest} <- [amount_before(tail, &parse/1)],
        said = with_x(head),
        said != nil,
        do: {said <> rest, amount, rest == ""}
  end

  # The head of a sentence that says what's "equal to" an amount, with X in its place.
  defp with_x(head) do
    Enum.find_value(
      [
        {~r/\b(gains?|loses?|pays?) life$/, "\\1 X life"},
        {~r/\b(deals?) damage$/, "\\1 X damage"},
        {~r/\b(deals?) damage (to .+)$/, "\\1 X damage \\2"},
        {~r/\b(draws?|mills?|discards?|exiles?|reveals?) (?:a number of )?cards$/, "\\1 X cards"},
        {~r/\ba number of (?=[^,.]+$)/, "X "},
        {~r/\badd an amount of (\{[WUBRGC]\})$/, "add X \\1"},
        {~r/\badd an amount of mana of (?=[^,.]+$)/, "add X mana of "},
        {~r/\bcreate an? ([^,.]*?tokens?) with power and toughness each$/, "create an X/X \\1"},
        {~r/\bbase power and toughness(?: are)?(?: each)?$/, "base power and toughness X/X"},
        {~r/\bwith (mana value|power|toughness) less than or$/, "with \\1 X or less"},
        {~r/\bwith (mana value|power|toughness) greater than or$/, "with \\1 X or greater"},
        {~r/\bwith (mana value|power|toughness)$/, "with \\1 X"}
      ],
      fn {said, x} -> if head =~ said, do: Regex.replace(said, head, x) end
    )
  end

  defp for_each(sentence) do
    first =
      with [_, tail] <- Regex.run(~r/^for each (.+)$/, sentence),
           {:ok, amount, ", " <> effect} <- amount_before(tail, &parse_each/1),
           false <- effect =~ ~r/\b(?:it|its|that|those|them|they|their|this way)\b/,
           do: [{effect, amount}],
           else: (_ -> [])

    last =
      for {at, len} <- positions(sentence, ~r/ for each /),
          at > 0,
          tail = binary_part(sentence, at + len, byte_size(sentence) - at - len),
          {:ok, amount, rest} <- [amount_before(tail, &parse_each/1)],
          do: {binary_part(sentence, 0, at), amount, rest}

    first = for {effect, amount} <- first, {said, n} <- times_x(effect), do: {said, n, amount, ""}

    last =
      for {head, amount, rest} <- last,
          {said, n} <- one_times_x(head),
          do: {said, n, amount, rest}

    for {said, n, amount, rest} <- first ++ last,
        do: {said <> rest, times(n, amount), rest == ""}
  end

  defp times(1, amount), do: amount
  defp times(n, amount), do: {:times, n, amount}

  # An effect done so many times over: the number each of its clauses says, as X.
  defp times_x(effect) do
    clauses =
      String.split(effect, ~r/ and (?=(?:you|each opponent) (?:draw|gain|lose|create|mill)s? )/)

    each = Enum.map(clauses, &one_times_x/1)

    case each do
      [[{a, n}], [{b, n}]] -> [{a <> " and " <> b, n}]
      _ -> whole_times_x(effect)
    end
  end

  defp whole_times_x(effect) do
    if effect =~
         ~r/, then | and (?:you |it |then |(?:draw|gain|lose|create|put|mill|deal|add|scry|discard|exile)s? )/,
       do: [],
       else: one_times_x(effect)
  end

  # An effect done so many times over: the number it says, as X (`[{effect, number}]`).
  defp one_times_x(effect) do
    pump =
      Regex.run(~r/^(.*\bgets? (?:an additional )?)\+(\d+)\/\+(\d+)( until end of turn)$/, effect)

    shrink =
      Regex.run(~r/^(.*\bgets? (?:an additional )?)-(\d+)\/-(\d+)( until end of turn)$/, effect)

    several =
      Regex.scan(
        ~r/\b(?:draws?|creates?|gains?|loses?|mills?|deals?|puts?|scry|surveil|adds?|discards?|exiles?|gets?|sacrifices?) #{@number_word}\b/,
        effect,
        return: :index
      )

    cost = Regex.run(~r/^(.*\bpays? )\{(\d+)\}$/, effect)

    cond do
      # "Unless you pay {2} for each ...": {X}.
      cost != nil ->
        [_, head, n] = cost
        [{head <> "{X}", String.to_integer(n)}]

      pump != nil or shrink != nil ->
        sign = if pump, do: "+", else: "-"
        [_, head, p, t, rest] = pump || shrink

        case Enum.uniq([String.to_integer(p), String.to_integer(t)]) -- [0] do
          [n] ->
            x = fn n -> if n == "0", do: "#{sign}0", else: "#{sign}X" end
            [{"#{head}#{x.(p)}/#{x.(t)}#{rest}", n}]

          _ ->
            []
        end

      length(several) == 1 ->
        [[_, {at, len}]] = several
        before = binary_part(effect, 0, at)
        n = binary_part(effect, at, len)
        rest = binary_part(effect, at + len, byte_size(effect) - at - len)
        [{before <> "X" <> plural(rest, n), number(n)}]

      true ->
        []
    end
  end

  defp plural(text, n) when n in ["a", "an", "one", "1"],
    do:
      Regex.replace(
        ~r/\b(card|token|counter|permanent|creature|land|artifact)\b(?! (?:creature |artifact )?(?:token|card))/,
        text,
        "\\1s",
        global: false
      )

  defp plural(text, _n), do: text

  defp number(n) when n in ["a", "an"], do: 1
  defp number(n), do: @numbers[n] || String.to_integer(n)

  @doc "The longest amount `text` begins with, and what's said after it; or :error."
  def before_more(text), do: amount_before(text, &parse/1)

  # The longest amount `tail` begins with, and what's said after it.
  defp amount_before(tail, read) do
    cuts =
      for {at, _} <-
            positions(
              tail,
              ~r/(?:,| (?:to|on|from|and|onto|into|until|under|you|divided|without|instead|can't|gets?|gains?|has|deals?|doesn't)\b)/
            ),
          do: at

    Enum.find_value([byte_size(tail) | Enum.reverse(cuts)], :error, fn at ->
      case read.(binary_part(tail, 0, at)) do
        {:ok, amount} -> {:ok, amount, binary_part(tail, at, byte_size(tail) - at)}
        :error -> nil
      end
    end)
  end

  defp positions(text, regex),
    do: for([{at, len} | _] <- Regex.scan(regex, text, return: :index), do: {at, len})

  ## Amounts

  @doc "The amount all of `text` is, what it says it's of left open (`{:said, who}`); or :error."
  @spec parse(String.t()) :: {:ok, term()} | :error
  # (Of a spell: what it was once it had been cast.)
  def parse(text) do
    case String.split(text, " as you cast ~") do
      [text, ""] -> with {:ok, amount} <- parse(text), do: {:ok, {:as_cast, amount}}
      _ -> of_a_player(text, &Quantity.read/1)
    end
  end

  @doc "The same of what \"for each\" counts."
  @spec parse_each(String.t()) :: {:ok, term()} | :error
  def parse_each(text), do: of_a_player(text, &Quantity.each/1)

  # "The number of cards in that player's hand": what it is of theirs, read as yours.
  defp of_a_player(text, read) do
    yours =
      Enum.find_value(
        [
          {~r/\bthat player('s| controls| owns| has)\b/, :that_player},
          {~r/\bits controller('s| controls)\b/, :its_controller},
          {~r/\b(?:that|the) #{@thing}'s controller('s| controls)\b/, :that_controller},
          {~r/\btarget opponent('s| controls)\b/, {:target, :opponent}},
          {~r/\btarget player('s| controls)\b/, {:target, :player}},
          {~r/\bthe chosen player('s| controls)\b/, :that_player},
          {~r/\b(?:defending player|your opponents?|that opponent)('s?| control| controls)(?=\s|$)/,
           :opponent},
          {~r/\b(their|they controlled|they control|they lost|they gained|they've|they have)\b/,
           :they}
        ],
        fn {theirs, who} ->
          if text =~ theirs, do: {Regex.replace(theirs, text, fn _, what -> yours(what) end), who}
        end
      )

    case {said(text, read), yours} do
      {{:ok, amount}, _} ->
        {:ok, amount}

      {:error, {yours, who}} ->
        with {:ok, amount} <- said(yours, read), do: {:ok, {:as_player, {:said, who}, amount}}

      _ ->
        :error
    end
  end

  defp yours(what) when what in ["'s", "'", "their"], do: "your"
  defp yours(what) when what in [" control", " controls", "they control"], do: "you control"
  defp yours(" owns"), do: "you own"
  defp yours(" has"), do: "you have"
  defp yours("they lost"), do: "you lost"
  defp yours("they controlled"), do: "you controlled"
  defp yours("they gained"), do: "you gained"
  defp yours("they've"), do: "you've"
  defp yours("they have"), do: "you have"

  # What the amount is of, set aside as words the lexer keeps, then `{:said, who}` tokens.
  defp said(text, read) do
    {text, who} = Enum.reduce(whose(), {text, []}, &set_aside/2)

    tokens =
      for token <- Lexer.lex(text) do
        with {:word, "whose" <> i} <- token,
             {i, ""} <- Integer.parse(i),
             do: {:said, Enum.at(who, i)},
             else: (_ -> token)
      end

    read.(tokens)
  end

  # Every place it says so: "its power plus its toughness".
  defp set_aside({said, who} = rule, {text, found}) do
    case Regex.run(said, text) do
      nil ->
        {text, found}

      [_ | captured] ->
        {measure, whose} = who.(captured)
        word = String.trim_trailing(" whose#{length(found)} #{measure}")
        set_aside(rule, {Regex.replace(said, text, word, global: false), found ++ [whose]})
    end
  end

  defp whose do
    [
      {~r/\bthe (?:amount of )?life lost this way\b/,
       fn [] -> {"", {:term, {:total_this_way, :life_lost}}} end},
      # (Of the event that triggered the ability.)
      {~r/\b(?:that damage|the amount of life you gained|the damage dealt|the amount of damage (?:it|~|they|those creatures) dealt to that player)$/,
       fn [] -> {"", {:term, {:said, :event_amount}}} end},
      {~r/\bthe #{@measure} of target (.+?)(?= plus| minus|, rounded|$)/,
       fn [m, t] -> {m, {:target, t}} end},
      {~r/\btarget ([^']+?)'s #{@measure}\b/, fn [t, m] -> {m, {:target, t}} end},
      {~r/\bthe #{@measure} of the (?:\w+ )??#{@done}(?: \w+)?(?= plus| minus|, rounded|$)/,
       fn [m, d] -> {m, @done_atoms[d]} end},
      # (201.2: how many cards in graveyards have its name.)
      {~r/\bthe number of cards in all graveyards with the same name as (?:that|the) spell\b/,
       fn [] -> {"namesakes", :that} end},
      # (105.2: how many colours it has.)
      {~r/^of its colors$/, fn [] -> {"colours", :it} end},
      {~r/\bthe number of colors (?:that|the) #{@thing} (?:is|was)\b/,
       fn [] -> {"colours", :that} end},
      {~r/\bthe number of colors it (?:is|was)\b/, fn [] -> {"colours", :it} end},
      {~r/\bthe #{@measure} of the #{@thing} #{@done} this way\b/,
       fn [m, d] -> {m, @done_atoms[d]} end},
      {~r/\bthe #{@done} (?:\w+ )?#{@thing}(?: card)?'s #{@measure}\b/,
       fn [d, m] -> {m, @done_atoms[d]} end},
      {~r/\bthe #{@measure} of (?:that|the) #{@thing}(?= plus| minus|, rounded|$)/,
       fn [m] -> {m, :that} end},
      {~r/\b(?:that|the) card's #{@measure}\b/, fn [m] -> {m, :that_card} end},
      {~r/\b(?:that|the) #{@thing}'s #{@measure}\b/, fn [m] -> {m, :that} end},
      {~r/\b(?:the )?(?:enchanted|equipped) #{@thing}'s #{@measure}\b/,
       fn [m] -> {m, :attached} end},
      {~r/~'s #{@measure}\b/, fn [m] -> {m, :self} end},
      {~r/\bits #{@measure}\b/, fn [m] -> {m, :it} end},
      {~r/\b(?<=counter on|counters on) it\b/, fn [] -> {"", :it} end},
      {~r/\b(?<=counter on|counters on) (?:that|the) #{@thing}\b/, fn [] -> {"", :that} end},
      {~r/\b(?<=counter on|counters on) (?:enchanted|equipped) #{@thing}\b/,
       fn [] -> {"", :attached} end}
    ]
  end

  @doc "The measure at the start of `tokens`: \"power\", \"mana value\"."
  def measure([{:word, "mana"}, {:word, "value"} | rest]), do: {:ok, :mana_value, rest}

  def measure([{:word, m} | rest]) when m in ["colours", "namesakes"],
    do: {:ok, if(m == "colours", do: :colours, else: :namesakes), rest}

  def measure([{:word, m} | rest]) when is_map_key(@measures, m), do: {:ok, @measures[m], rest}
  def measure(_), do: :error

  @doc """
  The amount all of `text` is, said by a permanent or spell of itself and what it's attached to
  (`it?`: "it" is the one that says so); or :error.
  """
  @spec own(String.t(), boolean()) :: {:ok, term()} | :error
  def own(text, it?), do: settle_own(parse(text), it?)

  @doc "The same of what \"for each\" counts."
  @spec own_each(String.t(), boolean()) :: {:ok, term()} | :error
  def own_each(text, it?), do: settle_own(parse_each(text), it?)

  defp settle_own(:error, _it?), do: :error

  defp settle_own({:ok, amount}, it?) do
    resolve(amount, fn
      :self -> {:ok, :source}
      :it when it? -> {:ok, :source}
      who when who in [:attached, :opponent] -> {:ok, who}
      # (An Aura's or Equipment's "its" is what it's attached to.)
      :its_controller when not it? -> {:ok, :attached_controller}
      _ -> :error
    end)
  end

  @doc "`amount` with each `{:said, who}` in it settled by `settle` (`{:ok, of} | :error`), or :error."
  @spec resolve(term(), (term() -> {:ok, term()} | :error)) :: {:ok, term()} | :error
  def resolve({:said, who}, settle), do: settle.(who)

  def resolve(tuple, settle) when is_tuple(tuple) do
    with {:ok, list} <- tuple |> Tuple.to_list() |> resolve(settle),
         do: {:ok, List.to_tuple(list)}
  end

  def resolve(list, settle) when is_list(list) do
    Enum.reduce_while(list, {:ok, []}, fn term, {:ok, done} ->
      case resolve(term, settle) do
        {:ok, term} -> {:cont, {:ok, [term | done]}}
        :error -> {:halt, :error}
      end
    end)
    |> then(&with {:ok, done} <- &1, do: {:ok, Enum.reverse(done)})
  end

  def resolve(term, _settle), do: {:ok, term}
end
