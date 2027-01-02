defmodule Doppelgang.Agents.Option do
  @moduledoc """
  What a legal option of a decision (`Doppelgang.Decision`) is about, for every kind of choice alike: the objects it
  names and its numbers. An option is a tag and what belongs to it, and an integer in it is an object's id unless the
  tag counts with it (`{:x, 3}`, `{:divide, 2}`): a small number is never taken for a card.
  """

  alias Doppelgang.Object

  # Tags whose integers are amounts or places, not ids.
  @counts [:x, :times, :divide, :energy, :life, :pay_life, :additional, :replicate, :squad] ++
            [:offspring, :sacrifice_copies, :waterbend, :from_top, :trigger_first, :modes, :loop] ++
            [:attack_player, :pay, :player]

  # Tags whose second integer is another object's id; of any other it says which ability or how many.
  @pairs [:attack, :block]

  @doc """
  The objects `option` names, as lists of ids: most name one (`[[5]]`), an arrangement of cards has a list for each
  place (kept and sent away, `{:scry, [1], [2, 3]}`).
  """
  def groups(option) when is_tuple(option) do
    [tag | rest] = Tuple.to_list(option)
    if tag in @counts, do: [], else: rest |> Enum.take(reach(tag)) |> Enum.flat_map(&group/1)
  end

  def groups(_option), do: []

  defp reach(tag) when tag in @pairs or tag in [:scry, :surveil], do: 2
  defp reach(_tag), do: 1

  defp group(id) when is_integer(id), do: [[id]]
  defp group({kind, id}) when kind in [:permanent, :spell, :card] and is_integer(id), do: [[id]]
  # Damage split among blockers and the player: those that get any.
  defp group([{_, n} | _] = split) when is_integer(n),
    do: [for({id, n} <- split, is_integer(id), n > 0, do: id)]

  defp group(list) when is_list(list), do: [Enum.filter(list, &is_integer/1)]
  defp group(_other), do: []

  @doc "Every object's id in `option`."
  def ids(option), do: option |> groups() |> Enum.concat()

  @doc "The numbers of `option`: amounts, or the places of modes."
  def numbers({tag, n}) when tag in @counts and is_integer(n), do: [n]

  def numbers({tag, list}) when tag in @counts and is_list(list),
    do: Enum.filter(list, &is_integer/1)

  def numbers({:assign, split}) when is_list(split),
    do: for({_, n} <- split, is_integer(n), do: n)

  def numbers({:target, _target, n}) when is_integer(n), do: [n]
  def numbers({:top_or_bottom, {:from_top, n}}), do: [n]
  def numbers(_option), do: []

  @doc "The player `option` is about, or nil."
  def player({:target, {:player, p}}), do: p
  def player({:target, {:player, p}, _}), do: p
  def player({:attack_player, p}), do: p
  def player({:host, {:player, p}}), do: p
  def player(_option), do: nil

  @doc "The object with this id wherever the player can see it, or nil."
  def find(view, id) do
    look = fn zone -> Enum.find(zone, &(&1.id == id)) end

    look.(view.hand) || look.(view.battlefield) || look.(view.players[view.player].graveyard) ||
      look.(Map.get(view, :shown, [])) || look.(view.stack) ||
      Enum.find_value(view.players, fn {_, p} ->
        look.(p.graveyard) || look.(p.exile) || look.(p.companion)
      end) || look.(Map.get(view, :library_top, []))
  end

  @doc """
  The object `option` is mostly about, or nil: the first it names; of modes the spell or ability as it is with only
  those; of triggers to put in order the one it puts first.
  """
  def object(view, {:modes, chosen}) when is_list(chosen), do: in_mode(view, chosen)

  def object(%{pending: {:order_triggers, _, waiting, _}}, {:trigger_first, i}) do
    with %{card: card, controller: p} <- Enum.at(waiting, i),
         do: %Object{id: -1, card: card, owner: p, controller: p}
  end

  def object(view, option) do
    case option |> groups() |> Enum.find(&(&1 != [])) do
      [id | _] -> find(view, id)
      _ -> nil
    end
  end

  # The spell or ability that asks, its card doing what the chosen modes do and nothing else.
  defp in_mode(view, chosen) do
    asked = Map.get(view, :asked, %{})
    object = find(view, asked[:spell] || asked[:ability])

    case object do
      %{ability: %{modes: [_ | _] = modes, targets: targets}} ->
        doing(object, modes, targets, chosen)

      %{card: %{spell: %{modes: [_ | _] = modes, targets: targets}}} ->
        doing(object, modes, targets, chosen)

      _ ->
        nil
    end
  end

  defp doing(%{card: card} = object, modes, targets, chosen) do
    picked = for i <- chosen, mode = Enum.at(modes, i), do: mode

    aimed =
      for m <- picked,
          i <- Map.get(m, :targets) || [],
          is_integer(i),
          t = Enum.at(targets, i),
          do: t

    spell = %{targets: aimed, effects: Enum.flat_map(picked, & &1.effects)}
    base = %{card | name: "#{card.name}, modes #{inspect(chosen)}", triggers: [], abilities: []}

    %{object | card: %{base | spell: Map.merge(card.spell || %{}, Map.put(spell, :modes, nil))}}
  end
end
