defmodule Doppelgang.Agents.Facts do
  @moduledoc """
  Inputs of an option that came last (`Doppelgang.Agents.Student`), all plain facts of the table that a player would look at, none of them
  advice: what asks for the choice and how it stands, the mana an option gives or uses up and the hand it is for, what a block
  comes to by combat arithmetic (510), and which word an option is where it names no object at all.

  `mix doppelgang.check_inputs` finds the choices for which something is missing here.
  """

  alias Doppelgang.{Card, Characteristics, Mana, Steps, Traits, Worth}
  alias Doppelgang.Agents.{Fight, Option}

  @asking ~w(asking_there asking_worth asking_mana_value asking_removes asking_draws asking_is_creature asking_power
             asking_toughness asking_damage asking_tapped asking_just_came)
  @colours [:W, :U, :B, :R, :G, :C]
  @mana Enum.map(@colours, &"gives_mana_#{&1}") ++
          ~w(gives_new_colours own_sources_of_it hand_it_makes_castable hand_castable_without_it hand_wants_its_colours)
  @words ~w(says_no says_to_top says_to_bottom says_to_graveyard) ++
           Enum.map(1..6, &"word_#{&1}") ++
           ~w(word_in_my_hand word_on_my_board word_on_their_board)
  @fight ~w(fight_kills fight_loses fight_worth_killed fight_worth_lost fight_damage_to_me fight_life_left fight_i_die
            fight_power_killed fight_power_lost fight_mana_killed fight_mana_lost)
  @combat ~w(its_opponents_in_combat power_against_it_in_combat its_host_is_mine its_host_power its_owner_is_me
             chosen_already second_mana_value second_is_land second_worth)
  @split ~w(split_to_player split_kills split_worth_killed)
  @none List.duplicate(0.0, length(@fight))

  @doc "The names of `inputs/3`; those of `fight/2` are the last `fights/0`."
  def names, do: @asking ++ @mana ++ @words ++ @combat ++ @split ++ @fight

  @doc "How many of the inputs are about a fight."
  def fights, do: length(@fight)

  @doc "An option's inputs (`names/0`), `obj` being the object it is mostly about, if any."
  def inputs(view, option, obj) do
    Enum.map(
      asking(view) ++
        mana(view, option, obj) ++
        words(view, option) ++ combat(view, obj) ++ second(view, option) ++ split(view, option),
      &number/1
    ) ++
      if(match?({:block, _, _}, option), do: fight(view, [option]), else: @none)
  end

  defp asking(view) do
    case Steps.asker(view) do
      {nil, nil} ->
        List.duplicate(0, length(@asking))

      {source, asker} ->
        traits = Traits.of(asker.card)
        there? = source != nil and Enum.any?(view.battlefield, &(&1.id == source.id))
        creature? = there? and Characteristics.creature?(view, source)

        {power, toughness} =
          if creature?, do: Characteristics.power_toughness(view, source), else: {0, 0}

        [
          there?,
          Worth.of(view, asker.owner, asker.card.name),
          Card.mana_value(asker.card) / 6,
          traits.removal,
          traits.draws,
          creature?,
          (power || 0) / 6,
          (toughness || 0) / 6,
          if(there?, do: source.damage / 6, else: 0),
          there? and source.tapped,
          there? and source.summoning_sick
        ]
    end
  end

  ## Mana

  defp mana(view, option, obj) do
    case given(view, option, obj) do
      [] ->
        List.duplicate(0, length(@mana))

      gives ->
        me = view.player
        id = obj && obj.id

        others =
          for o <- view.battlefield,
              o.controller == me and o.id != id,
              makes = makes(o.card),
              makes != [],
              do: {o, makes}

        colours = others |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq()
        open = for {%{tapped: false}, makes} <- others, do: makes
        open_colours = open |> Enum.concat() |> Enum.uniq()

        hand = for o <- view.hand, o.id != id, not Card.land?(o.card), do: Traits.of(o.card)
        fits = fn t, colours -> t.colours -- colours == [] end
        wants = Enum.count(hand, fn t -> Enum.any?(t.colours, &(&1 in gives)) end)

        Enum.map(@colours, &(&1 in gives)) ++
          [
            length((gives -- [:C]) -- colours) / 3,
            Enum.count(others, fn {_, makes} -> Enum.any?(makes, &(&1 in gives)) end) / 6,
            Enum.count(hand, &(not fits.(&1, colours) and fits.(&1, colours ++ gives))) / 3,
            Enum.count(hand, &(&1.mv <= length(open) and fits.(&1, open_colours))) / 3,
            wants / 3
          ]
    end
  end

  # The colours of mana an option is about: one it names, or those the permanent or land it names makes.
  defp given(_view, {_, colour}, nil), do: named(colour)
  defp given(_view, {:pay, colour}, _obj), do: named(colour)
  defp given(_view, _option, nil), do: []

  defp given(view, {:activate, _, i}, %{card: card} = o) do
    case Enum.at(Characteristics.abilities(view, o), i) do
      %{kind: :mana, add: %{} = add} ->
        add
        |> Map.keys()
        |> Enum.flat_map(&Mana.colours_of/1)
        |> Enum.uniq()
        |> Enum.filter(&(&1 in @colours))

      _ ->
        makes(card)
    end
  end

  defp given(_view, _option, %{card: card}), do: makes(card)

  defp named(colour) when colour in @colours, do: [colour]
  defp named({:rider, _, _} = key), do: Mana.colours_of(key) |> Enum.filter(&(&1 in @colours))
  defp named(_word), do: []

  defp makes(card) do
    key = {__MODULE__, card.name, :erlang.phash2(card.abilities)}

    with nil <- Process.get(key) do
      made = card |> Card.land_colours() |> Enum.filter(&(&1 in @colours))
      Process.put(key, made)
      made
    end
  end

  ## Words

  @no [:no, :decline, :fail_to_find, :done, :pass, :no_more, :no_target]

  # (Six bits of the word: which it is, for whoever learns what it does. What says no is told from its name.)
  defp words(view, option) do
    case word(option) do
      # (Of two things to do with the same permanent, which: the option's own tag.)
      nil when is_tuple(option) ->
        [0, 0, 0, 0] ++ bits(Atom.to_string(elem(option, 0))) ++ [0, 0, 0]

      nil ->
        List.duplicate(0, length(@words))

      word ->
        text = to_string(word)

        on =
          &Enum.count(view.battlefield, fn o -> &1.(o.controller) and called?(o.card, word) end)

        [
          word in @no or String.starts_with?(text, "no_"),
          word in [:top, :library_top],
          word in [:bottom, :library_bottom],
          word == :graveyard
        ] ++
          bits(text) ++
          [
            Enum.count(view.hand, &called?(&1.card, word)) / 5,
            on.(&(&1 == view.player)) / 5,
            on.(&(&1 != view.player)) / 5
          ]
    end
  end

  defp bits(text) do
    hash = :erlang.phash2(text, 64)
    for n <- 0..5, do: Bitwise.band(Bitwise.bsr(hash, n), 1)
  end

  defp word(option) when is_atom(option) and option != nil, do: option

  defp word(option) when is_tuple(option) and tuple_size(option) == 2 do
    with {_, word} when (is_atom(word) and word != nil) or is_binary(word) <- option,
         do: word,
         else: (_ -> nil)
  end

  defp word(_option), do: nil

  defp called?(card, word),
    do:
      word == card.name or word in card.subtypes or word in card.types or
        word in Traits.of(card).colours

  ## Where the option's permanent stands

  # Who fights it in this combat, and what it is attached to.
  defp combat(_view, nil), do: [0, 0, 0, 0, 0, 0]

  defp combat(view, obj) do
    against =
      for {blocker, attacker} <- view.blocks,
          obj.id in [blocker, attacker],
          id = if(obj.id == blocker, do: attacker, else: blocker),
          o = Enum.find(view.battlefield, &(&1.id == id)),
          do: max(Characteristics.power(view, o) || 0, 0)

    host = is_integer(obj.attached_to) && Enum.find(view.battlefield, &(&1.id == obj.attached_to))

    [
      length(against),
      Enum.sum(against) / 6,
      if(host, do: host.controller == view.player, else: false),
      if(host, do: max(Characteristics.power(view, host) || 0, 0) / 6, else: 0),
      obj.owner == view.player,
      chosen(view, obj.id)
    ]
  end

  # How often this same choice has named it before: an earlier target of the spell, or one picked already.
  defp chosen(view, id) do
    {_, asker} = Steps.asker(view)
    before = if asker, do: List.wrap(asker.targets), else: []

    picked =
      with %{chosen: list} when is_list(list) <- Map.get(view, :asked, %{}),
           do: list,
           else: (_ -> [])

    Enum.count(before, &match?({_, ^id}, &1)) + Enum.count(picked, &(&1 == id))
  end

  # The second of the cards an option puts in order.
  defp second(view, option) do
    with [[_, id | _] | _] <- Option.groups(option), %{card: card} = o <- Option.find(view, id) do
      [Card.mana_value(card) / 6, Card.land?(card), Worth.of(view, o.owner, card.name)]
    else
      _ -> [0, 0, 0]
    end
  end

  ## Damage divided

  defp split(view, {:assign, split}) when is_list(split) do
    dead =
      for {id, n} <- split,
          is_integer(id) and is_integer(n),
          o = Enum.find(view.battlefield, &(&1.id == id)),
          n > 0 and n >= (Characteristics.toughness(view, o) || 0) - o.damage,
          do: o

    over = for {who, n} <- split, not is_integer(who) and is_integer(n), do: n
    [Enum.sum(over) / 6, length(dead) / 3, worth(view, dead)]
  end

  defp split(_view, _option), do: [0, 0, 0]

  defp worth(view, list),
    do: list |> Enum.map(&Worth.of(view, &1.owner, &1.card.name)) |> Enum.sum()

  ## Fights

  @doc "What `blocks` (the engine's options) come to if nobody does anything more, one attacker at a time (`Doppelgang.Agents.Fight.resolve/3`)."
  def fight(view, blocks) do
    find = fn id -> Enum.find(view.battlefield, &(&1.id == id)) end
    by = Enum.group_by(blocks, &elem(&1, 2), &elem(&1, 1))

    fights =
      for id <- view.attackers, attacker = find.(id) do
        blockers = for b <- Map.get(by, id, []), o = find.(b), do: o
        result = Fight.resolve(view, attacker, blockers)
        killed = if result.attacker_dies, do: [attacker], else: []
        # (What attacks something else than the player hurts nobody.)
        hurts =
          if Map.get(view.attack_targets, id) in [nil, view.player], do: result.to_player, else: 0

        {killed, Enum.filter(blockers, &(&1.id in result.dead)), hurts}
      end

    {killed, lost} = {Enum.flat_map(fights, &elem(&1, 0)), Enum.flat_map(fights, &elem(&1, 1))}
    damage = fights |> Enum.map(&elem(&1, 2)) |> Enum.sum()
    life = view.players[view.player].life
    sum = fn list, of -> list |> Enum.map(of) |> Enum.sum() end
    power = &max(Characteristics.power(view, &1) || 0, 0)
    value = &Card.mana_value(&1.card)

    Enum.map(
      [
        length(killed) / 3,
        length(lost) / 3,
        worth(view, killed),
        worth(view, lost),
        damage / 6,
        (life - damage) / 20,
        damage >= life,
        sum.(killed, power) / 6,
        sum.(lost, power) / 6,
        sum.(killed, value) / 6,
        sum.(lost, value) / 6
      ],
      &number/1
    )
  end

  defp number(true), do: 1.0
  defp number(false), do: 0.0
  defp number(n), do: n * 1.0
end
