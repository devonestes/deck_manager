defmodule Doppelgang.Stalemate do
  @moduledoc """
  "You can't lose the game and your opponents can't win the game": whether the player on the wrong end
  of it can still get out, asked at the end of every turn. If nothing they have left could touch
  what holds the game open, it is over there, as it would be between people:

    * with one player held up by it, the other can only run out of cards: they concede;
    * with both held up and neither able to do anything about the other's, it's a draw.

  What a player has left is every card in their library, hand and exile, what their permanents can still do, and
  the graveyard's cards that work from there (all of them, if something can get them back). A card
  counts as a way out unless everything it does is known not to be one (`answer?/2`), so a card this
  doesn't understand only makes the game go on. A creature that holds the game open and fought this turn
  could die fighting, so then the game goes on as well.
  """

  alias Doppelgang.{Card, Characteristics, State}

  # What can't take anything of an opponent's off the battlefield or its abilities away.
  @gentle [
    :draw,
    :create_tokens,
    :create_tapped_tokens,
    :create_attacking_tokens,
    :create_copies,
    :gain_life,
    :gain_life_equal_to,
    :lose_life,
    :lose_life_equal,
    :discard,
    :discard_hand,
    :discard_one,
    :choose_from_hand,
    :reveal_hand,
    :search_land,
    :search_card,
    :shuffle_library,
    :surveil,
    :scry,
    :mill,
    :dig,
    :look_top,
    :put_from_among,
    :put_rest,
    :put_from_hand,
    :reveal_top_to_hand,
    :exile_top,
    :may_play_exiled,
    :extra_land_plays,
    :add_mana,
    :pay_mana,
    :pay_energy,
    :get_energy,
    :become_monarch,
    :take_initiative,
    :venture,
    :untap,
    :untap_lands,
    :tap,
    :tap_or_untap,
    :haste,
    :double_counters,
    :adapt,
    :amass,
    :connive,
    :regenerate,
    :attach_to_token,
    :exile_return_transformed,
    :transform,
    :counter,
    :counter_unless_pays,
    :ninjutsu,
    :saddle,
    :train,
    :mobilize,
    :phase_out,
    :remove_counters,
    :pump_attackers,
    :cant_block,
    :unblockable
  ]

  # These only say when, whether or how often what is inside them happens.
  @wrappers [:may, :if, :each, :delayed, :reflexive, :must, :at_once, :repeat]

  @keywords [
    :flying,
    :trample,
    :haste,
    :vigilance,
    :lifelink,
    :first_strike,
    :double_strike,
    :hexproof,
    :indestructible,
    :menace,
    :reach,
    :deathtouch,
    :ward
  ]

  @doc """
  How the game stands at the end of a turn: `{:win, player}` if the other player can neither win nor
  stop that, `:draw` if neither can, nil if it goes on.
  """
  def settled(%{order: [a, b]} = s) do
    case Characteristics.saying(s, :player_has) do
      [] ->
        nil

      saying ->
        case {held(s, saying, a) and stuck?(s, b), held(s, saying, b) and stuck?(s, a)} do
          {true, true} -> :draw
          {true, false} -> if not held(s, saying, b), do: {:win, a}
          {false, true} -> if not held(s, saying, a), do: {:win, b}
          {false, false} -> nil
        end
    end
  end

  def settled(_s), do: nil

  # Whether permanents say both that `p` can't lose and that their opponents can't win.
  defp held(s, saying, p) do
    flags =
      for o <- saying,
          State.has_by(s, o, :cant_lose) == p,
          State.has_by(s, o, :opponents_cant_win) == p,
          do: o

    flags != [] and not Enum.any?(flags, &fought?(s, &1))
  end

  defp fought?(s, o) do
    ids = [o.id, o.attached_to]

    Enum.any?(State.this_turn(s), fn
      {:attack, _, attackers} -> Enum.any?(attackers, &(elem(&1, 0) in ids))
      {:block, _, blocks} -> Enum.any?(blocks, &(elem(&1, 0) in ids))
      _ -> false
    end)
  end

  defp stuck?(s, p) do
    player = State.player(s, p)
    mine = for o <- s.battlefield, o.controller == p, do: o.card
    cards = for o <- player.library ++ player.hand ++ player.exile, do: o.card
    buried = for o <- player.graveyard, do: o.card
    back? = Enum.any?(mine ++ cards ++ buried, &known(&1, :digs))

    not (Enum.any?(mine, &known(&1, :in_play)) or Enum.any?(cards, &known(&1, :to_come)) or
           Enum.any?(buried, &known(&1, if(back?, do: :to_come, else: :buried))))
  end

  # `answer?/2` for cards as printed, worked out once per card.
  defp known(card, where) do
    key =
      {__MODULE__, card.name, :erlang.phash2({card.triggers, card.abilities, card.spell}), where}

    case :persistent_term.get(key, nil) do
      nil ->
        found = answer?(card, where)
        :persistent_term.put(key, found)
        found

      found ->
        found
    end
  end

  @doc """
  Whether `card` could do something about an opponent's permanent: still `:to_come` (cast or put onto the
  battlefield), `:in_play` already (not what it did as it entered) or `:buried` (from the graveyard);
  `:digs` is whether it gets cards back from the graveyard.
  """
  def answer?(%Card{} = card, :digs), do: Enum.any?(parts(card), &digs?/1)

  def answer?(%Card{} = card, :buried) do
    parts = card.graveyard_abilities ++ card.graveyard_triggers
    from_there? = card.flashback != nil or card.escape != nil or card.retrace or card.aftermath
    Enum.any?(parts, &touches?/1) or (from_there? and answer?(card, :to_come))
  end

  def answer?(%Card{} = card, :in_play) do
    lasting = Enum.reject(card.triggers, &match?(%{when: {:enters, :self, _}}, &1))
    Enum.any?(lasting ++ card.abilities, &touches?/1) or back?(card)
  end

  def answer?(%Card{} = card, :to_come),
    do:
      card.enchant != nil or Enum.any?(List.wrap(card.static) ++ card.statics, &harms?/1) or
        Enum.any?(parts(card), &touches?/1) or back?(card)

  # What a permanent does to others just by being there: only gains, or only for its controller's own.
  defp harms?(%{affects: {:yours, _}}), do: false

  defp harms?(%{} = static),
    do:
      Map.drop(static, [:keywords, :power, :toughness, :condition]) != %{} or
        Map.get(static, :keywords, []) -- @keywords != [] or
        not (gains?(Map.get(static, :power, 0)) and gains?(Map.get(static, :toughness, 0)))

  defp harms?(_static), do: true

  defp back?(%{back: %Card{} = back}), do: answer?(back, :to_come)

  defp back?(%{back: back} = card) when is_map(back),
    do: answer?(struct!(Card, Map.merge(%{name: card.name}, back)), :to_come)

  defp back?(_card), do: false

  # Everything a card says it does, `%{targets:, effects:}` each.
  defp parts(card) do
    spell = if card.spell, do: [card.spell | Map.get(card.spell, :modes) || []], else: []

    spell ++
      card.triggers ++
      card.abilities ++ card.hand_abilities ++ card.graveyard_abilities ++ card.graveyard_triggers
  end

  defp digs?(part),
    do: part |> Map.get(:targets, []) |> inspect() |> String.contains?("graveyard")

  defp touches?(part) do
    targets = Map.get(part, :targets) || []
    Enum.any?(Map.get(part, :effects) || [], &touches?(&1, targets))
  end

  defp touches?(%{effects: _} = part, _targets), do: touches?(part)

  defp touches?(effects, targets) when is_list(effects),
    do: Enum.any?(effects, &touches?(&1, targets))

  defp touches?(effect, targets) when is_tuple(effect) and tuple_size(effect) > 0 do
    [kind | rest] = Tuple.to_list(effect)

    cond do
      kind in @wrappers ->
        Enum.any?(rest, &((is_list(&1) or is_map(&1)) and touches?(&1, targets)))

      kind in [:create_tokens, :create_tapped_tokens, :create_attacking_tokens] ->
        token?(rest)

      kind in @gentle ->
        false

      kind in [:attach, :unattach] ->
        false

      kind == :put_counters ->
        hd(rest) != :p1p1 and not own?(effect, targets)

      kind == :grant ->
        not match?([[_ | _] = words | _] when is_list(words), rest) or hd(rest) -- @keywords != []

      kind == :pump and tuple_size(effect) > 2 ->
        not (gains?(elem(effect, 1)) and gains?(elem(effect, 2))) and not own?(effect, targets)

      true ->
        not own?(effect, targets)
    end
  end

  # A list of anything else (a filter, a cost) does nothing.
  defp touches?(_other, _targets), do: false

  defp gains?(n), do: is_integer(n) and n >= 0

  # What it does is done to its source, or to a target that has to be the player's own.
  defp own?(effect, targets) do
    case effect |> Tuple.to_list() |> tl() do
      [what | rest] when rest == [] or is_atom(what) or is_integer(what) ->
        what = Enum.find([what | rest], &(is_integer(&1) or &1 in [:source, :source_card, :self]))

        what in [:source, :source_card, :self] or
          (is_integer(what) and mine?(Enum.at(targets, what)))

      _ ->
        false
    end
  end

  defp mine?(nil), do: false

  defp mine?(requirement) do
    text = inspect(requirement, limit: :infinity)

    String.contains?(text, "controller: :you") or String.contains?(text, "{:controller, :you}") or
      String.contains?(text, "in_your_graveyard")
  end

  # A token can have abilities of its own.
  defp token?(rest) do
    case Enum.find(rest, &is_binary/1) do
      nil -> true
      name -> name in Card.tokens() and answer?(Card.token(name), :to_come)
    end
  end
end
