defmodule Doppelgang.Audit.Play do
  @moduledoc """
  One game of `mix doppelgang.audit`: decks of a cube's cards with every colour of mana, some
  of the cards already on the battlefield and in the graveyards, and random choices that lean
  to doing something over passing. Gives `%{actions:, used:, did:, faults:}`.
  """

  alias Doppelgang.{Audit, Card, State}
  alias Doppelgang.Audit.Coverage

  @basics ~w(Plains Island Swamp Mountain Forest)
  @max_actions 1_500

  @doc """
  Plays the game `seed` decides. `unused` are the parts still to be used (`Coverage.parts/1`),
  whose cards the decks are made of first, or of the cards `only`; `did` the instructions
  already seen to do something (`Coverage.following/2`).
  """
  def game(names, unused, did, seed, only \\ nil) do
    :rand.seed(:exsss, seed)
    wanted = only || wanted(unused, names)
    decks = for _ <- 1..2, do: deck(names, wanted)
    s = Doppelgang.new(decks, seed: seed, shuffle: false)

    acc = %{
      actions: 0,
      used: MapSet.new(),
      faults: [],
      unused: by_card(unused),
      told: %{},
      did: did
    }

    tracer = Coverage.trace()
    acc = play(s, Audit.start(s), acc, rem(seed, 4) != 0)
    steps = Coverage.traced(tracer)
    %{actions: acc.actions, used: MapSet.union(acc.used, steps), did: acc.did, faults: acc.faults}
  end

  # The cards with unused parts, a face's being its whole card's.
  defp wanted(unused, names) do
    known = MapSet.new(names)

    for part <- Enum.shuffle(unused),
        name = Card.whole(Card.get_any(elem(part, 1))).name,
        MapSet.member?(known, name),
        uniq: true,
        do: name
  end

  defp by_card(unused) do
    Enum.group_by(for({:field, _, _, _} = part <- unused, do: part), &elem(&1, 1))
  end

  # 60 cards, those wanted on top.
  defp deck(names, wanted) do
    first = Enum.take_random(wanted, 8)
    rest = Enum.take_random(names, 27)
    lands = Enum.flat_map(@basics, &List.duplicate(&1, 5))
    {top, below} = (rest ++ lands) |> Enum.shuffle() |> Enum.split(4)
    Enum.shuffle(top ++ Enum.take(first, 5)) ++ Enum.shuffle(Enum.drop(first, 5) ++ below)
  end

  defp play(s, start, acc, rich?) do
    case Doppelgang.decision(s) do
      nil ->
        acc

      _ when acc.actions >= @max_actions ->
        acc

      %{kind: :priority} when rich? and s.turn == 1 and s.step == :main1 and s.stack == [] ->
        s |> enrich() |> play(start, acc, false)

      decision ->
        acc = if :rand.uniform(20) == 1, do: options(s, decision, acc), else: acc
        action = choose(s, decision, acc)

        case act(s, action) do
          {:ok, next} ->
            faults = Audit.check(start, s, next)
            acc = Enum.reduce(faults, acc, &fault(&2, &1, s, action))
            acc = if :rand.uniform(3) == 1 or acts?(action), do: ablate(s, action, acc), else: acc
            acc = followed(acc, s, action)
            acc = %{acc | actions: acc.actions + 1}
            play(next, start, acc, rich?)

          {:raised, message} ->
            fault(acc, {:raised, {action, message}}, s, action)
        end
    end
  end

  # Casting, activating and passing on are where a part is used; choices less often.
  defp acts?(:pass), do: false
  defp acts?(action) when is_tuple(action), do: elem(action, 0) in [:cast, :cast_with, :activate]
  defp acts?(_action), do: false

  defp act(s, action) do
    {:ok, _} = Doppelgang.act(s, action)
  rescue
    e -> {:raised, Exception.format(:error, e, __STACKTRACE__)}
  end

  defp options(s, %{options: options}, acc) do
    s
    |> Audit.check_options(Enum.take_random(options, 12))
    |> Enum.reduce(acc, fn {_, detail} = found, acc -> fault(acc, found, s, elem(detail, 0)) end)
  end

  # Once a game for each kind on each card.
  defp fault(acc, {kind, detail}, s, action) do
    key = {kind, detail |> inspect() |> String.replace(~r/\d+/, "")}

    if Map.has_key?(acc.told, key),
      do: acc,
      else: %{
        acc
        | told: Map.put(acc.told, key, true),
          faults: [{kind, detail, {s, action}} | acc.faults]
      }
  end

  # Passing is one option among many: taken a quarter of the time, or the game would stall.
  defp choose(s, %{kind: :priority, options: options}, acc) do
    others = options -- [:pass]

    cond do
      others == [] -> :pass
      :rand.uniform(4) == 1 -> :pass
      true -> others |> prefer(s, acc) |> Enum.random()
    end
  end

  defp choose(_s, %{kind: :mulligan}, _acc), do: :keep
  defp choose(_s, %{kind: :loop}, _acc), do: {:loop, 0}
  defp choose(_s, %{options: options}, _acc), do: Enum.random(options)

  # Half the time something of a card that has a part still to be used, and seldom a mana
  # ability on its own.
  defp prefer(options, s, acc) do
    names = Map.new(for {_, o} <- Audit.objects(s), do: {o.id, o.card.name})
    of_card = &(is_tuple(&1) and Map.has_key?(acc.unused, names[elem(&1, 1)]))
    lands = MapSet.new(for o <- s.battlefield, o.card.name in @basics, do: o.id)
    mana? = &(match?({:activate, _, _}, &1) and MapSet.member?(lands, elem(&1, 1)))

    wanted = Enum.filter(options, of_card)
    useful = Enum.reject(options, mana?)

    cond do
      wanted != [] and :rand.uniform(2) == 1 -> wanted
      useful != [] and :rand.uniform(10) > 1 -> useful
      true -> options
    end
  end

  # More to play with: lands and a few cards of each player's own deck on the battlefield, and
  # some in the graveyard; more life.
  defp enrich(s) do
    Enum.reduce(s.order, s, fn p, s ->
      s = State.update_player(s, p, &%{&1 | life: 40})
      library = Enum.shuffle(State.player(s, p).library)
      {basics, cards} = Enum.split_with(library, &(&1.card.name in @basics))
      lands = basics |> Enum.uniq_by(& &1.card.name) |> Kernel.++(Enum.take(basics, 3))
      permanents = Enum.filter(cards, &simple?(&1.card))
      out = Enum.take(permanents, :rand.uniform(4) - 1)
      buried = Enum.take(cards -- out, :rand.uniform(8) - 1)

      s =
        for o <- Enum.uniq(lands) ++ out, reduce: s do
          s ->
            {o, s} = State.move(s, p, :library, o.id, :battlefield)
            State.update_permanent(s, o.id, &%{&1 | tapped: false, summoning_sick: false})
        end

      Enum.reduce(buried, s, &(&2 |> State.move(p, :library, &1.id, :graveyard) |> elem(1)))
    end)
  end

  defp simple?(card),
    do:
      Card.permanent?(card) and :aura not in card.subtypes and card.enters_as_copy == nil and
        card.enters_unless == nil

  # For the cards in sight with parts still to be used: whether they make a difference here.
  defp ablate(s, action, acc) do
    names =
      for {place, o} <- Audit.objects(s),
          not match?({:library, _}, place),
          Map.has_key?(acc.unused, o.card.name),
          uniq: true,
          do: o.card.name

    names = Enum.take_random(names, 4)
    as_it_is = names != [] && Coverage.as_it_is(s, action)

    Enum.reduce(names, acc, fn name, acc ->
      {used, unused} =
        Enum.split_with(acc.unused[name], &Coverage.made_a_difference?(s, &1, action, as_it_is))

      left =
        if unused == [],
          do: Map.delete(acc.unused, name),
          else: Map.put(acc.unused, name, unused)

      %{acc | unused: left, used: MapSet.union(acc.used, MapSet.new(used))}
    end)
  end

  defp followed(acc, s, action) do
    new =
      for step <- Coverage.following(s, action),
          not MapSet.member?(acc.did, step),
          Coverage.did_something?(s, step, action),
          into: acc.did,
          do: step

    %{acc | did: new}
  end
end
