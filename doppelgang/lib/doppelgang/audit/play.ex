defmodule Doppelgang.Audit.Play do
  @moduledoc """
  One game of `mix doppelgang.audit`: decks of a cube's cards with every colour of mana, some
  of the cards already on the battlefield and in the graveyards, and random choices that lean
  to doing something over passing. Gives `%{actions:, used:, did:, faults:}`.
  """

  alias Doppelgang.{Audit, Card, Companion, State}
  alias Doppelgang.Audit.Coverage

  @basics ~w(Plains Island Swamp Mountain Forest)
  @max_actions 1_500

  @doc """
  Plays the game `seed` decides. `unused` are the parts still to be used (`Coverage.parts/1`),
  whose cards the decks are made of first, or of the cards `only`; `did` the instructions
  already seen to do something (`Coverage.following/2`). `each` is called with the state before
  each action, the action and the state after it.

  Where the parts are `{:cast, name}`, only whether each card has been cast or played counts: many cards
  are gone through quickly, the decks made of those not cast yet.
  """
  def game(names, unused, did, seed, only \\ nil, each \\ fn _, _, _ -> :ok end) do
    quick? = match?([{:cast, _} | _], Enum.take(unused, 1))
    :rand.seed(:exsss, seed)
    wanted = only || wanted(unused, names)
    decks = for _ <- 1..2, do: deck(names, wanted, if(quick?, do: 30, else: 8))
    s = Doppelgang.new(decks, seed: seed, shuffle: false)

    acc = %{
      actions: 0,
      used: MapSet.new(),
      faults: [],
      unused: by_card(unused),
      told: %{},
      did: did,
      each: each,
      quick?: quick?
    }

    tracer = if quick?, do: nil, else: Coverage.trace()
    acc = play(s, Audit.start(s), acc, rem(seed, 4) != 0)
    steps = if quick?, do: MapSet.new(), else: Coverage.traced(tracer)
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

  # 60 cards, those wanted on top. A third of the decks have a companion, if the cube has any,
  # and are made of the cards that suit it.
  defp deck(names, wanted, n) do
    companions = for name <- names, Card.get(name).companion != nil, do: name

    if companions != [] and :rand.uniform(3) == 1 do
      companion = Enum.random(Enum.filter(companions, &(&1 in wanted)) ++ companions)
      condition = Card.get(companion).companion
      others = names |> List.delete(companion) |> Enum.map(&Card.get/1)
      part = condition |> Companion.restrict(others) |> Enum.random()
      suited = MapSet.new(part, & &1.name)

      suited
      |> Enum.to_list()
      |> shuffled(Enum.filter(wanted, &(&1 in suited)), condition, n)
      |> Companion.attach(companion)
    else
      shuffled(names, wanted, nil, n)
    end
  end

  defp shuffled(names, wanted, condition, n) do
    first = Enum.take_random(wanted, n)
    # One of each card, for a condition on what's together in the deck.
    names = if condition == nil, do: names, else: names -- first
    rest = Enum.take_random(names, 35 - n)
    lands = Enum.flat_map(@basics, &List.duplicate(&1, 5))
    {top, below} = (rest ++ lands) |> Enum.shuffle() |> Enum.split(4)
    Enum.shuffle(top ++ Enum.take(first, 5)) ++ Enum.shuffle(Enum.drop(first, 5) ++ below)
  end

  defp play(s, start, acc, rich?) do
    case decision(s) do
      {:raised, message} ->
        fault(acc, {:raised, {:decision, message}}, s, nil)

      nil ->
        acc

      _ when acc.actions >= @max_actions ->
        acc

      # Something must always be possible.
      %{options: [], kind: kind} when kind != :loop ->
        fault(acc, {:no_options, kind}, s, nil)

      %{kind: :priority} when rich? and s.turn == 1 and s.step == :main1 and s.stack == [] ->
        s |> enrich() |> play(start, acc, false)

      %{options: [], kind: kind, player: p} ->
        fault(acc, {:no_options, {nil, kind, p}}, s, nil)

      decision ->
        acc = if :rand.uniform(20) == 1, do: options(s, decision, acc), else: acc
        action = choose(s, decision, acc)

        case act(s, action) do
          {:ok, next} ->
            acc.each.(s, action, next)
            faults = Audit.check(start, s, next)
            acc = Enum.reduce(faults, acc, &fault(&2, &1, s, action))

            acc = used(acc, s, action)
            acc = %{acc | actions: acc.actions + 1}
            play(next, start, acc, rich?)

          {:raised, message} ->
            fault(acc, {:raised, {action, message}}, s, action)
        end
    end
  end

  defp used(%{quick?: true} = acc, s, action) do
    if is_tuple(action) and elem(action, 0) in [:cast, :cast_with, :flashback, :play_land],
      do:
        for(o <- of_action(s, action), do: {:cast, Card.whole(o.card).name})
        |> Enum.reduce(acc, &%{&2 | used: MapSet.put(&2.used, &1)}),
      else: acc
  end

  defp used(acc, s, action) do
    acc = if :rand.uniform(4) == 1 or acts?(s, action), do: ablate(s, action, acc), else: acc
    followed(acc, s, action)
  end

  # Casting, activating and resolving are where a part is used; choices less often.
  defp acts?(s, :pass), do: s.stack != [] and MapSet.size(s.passed) == length(s.order) - 1

  defp acts?(_s, action) when is_tuple(action),
    do: elem(action, 0) in [:cast, :cast_with, :flashback, :activate, :play_land, :turn_face_up]

  defp acts?(_s, _action), do: false

  defp decision(s) do
    Doppelgang.decision(s)
  rescue
    e -> {:raised, Audit.told(e, __STACKTRACE__, s, nil)}
  end

  defp act(s, action) do
    {:ok, _} = Doppelgang.act(s, action)
  rescue
    e -> {:raised, Audit.told(e, __STACKTRACE__, s, action)}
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

            State.update_permanent(
              s,
              o.id,
              &%{&1 | tapped: false, summoning_sick: false, counters: more_loyalty(&1.counters)}
            )
        end

      Enum.reduce(buried, s, &(&2 |> State.move(p, :library, &1.id, :graveyard) |> elem(1)))
    end)
  end

  # Enough for a planeswalker's last ability.
  defp more_loyalty(%{loyalty: n} = counters), do: %{counters | loyalty: n + 7}
  defp more_loyalty(counters), do: counters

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

    # What it's about first: what resolves, or what's cast or activated.
    about =
      for o <- Enum.take(s.stack, 1) ++ of_action(s, action),
          Map.has_key?(acc.unused, o.card.name),
          uniq: true,
          do: o.card.name

    names = Enum.uniq(about ++ Enum.take_random(names, 3))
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

  defp of_action(s, action) when is_tuple(action),
    do: for({_, o} <- Audit.objects(s), o.id == elem(action, 1), do: o)

  defp of_action(_s, _action), do: []
end
