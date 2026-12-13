defmodule DeckManager.Play.Policy do
  @moduledoc """
  How a player makes one kind of decision. A player has a policy per decision
  kind (`"mulligan"`, `"priority"`, `"attack"`, `"block"`, `"targets"`, ...),
  falling back to `DeckManager.Play.Policy.Forge` for kinds it doesn't name.

  `decide/3` gets the decision as the harness describes it (kind, options,
  min/max, context), the player's own view of the game (never the opponent's
  hidden cards), and the policy's state; it returns a choice in the harness's
  format for that kind, or `:forge` to let Forge's AI answer this one.
  """

  @type decision :: map
  @type view :: map
  @type choice :: term | :forge

  @callback init(opts :: keyword) :: term
  @callback decide(decision, view, state :: term) :: {choice, term}

  @doc "Whether a policy ever answers itself (anything but Forge is handed the decision)."
  def forge?(DeckManager.Play.Policy.Forge), do: true
  def forge?(_), do: false
end

defmodule DeckManager.Play.Policy.Forge do
  @moduledoc "Lets Forge's AI make the decision. Kinds with this policy aren't handed to the runner at all."
  @behaviour DeckManager.Play.Policy

  @impl true
  def init(_opts), do: nil

  @impl true
  def decide(_decision, _view, state), do: {:forge, state}
end

defmodule DeckManager.Play.Policy.Random do
  @moduledoc """
  A random legal choice for every kind of decision: a fuzz test of the bridge
  and a floor to measure other policies against. Seeded per player.
  """
  @behaviour DeckManager.Play.Policy

  @impl true
  def init(opts), do: :rand.seed_s(:exsss, {Keyword.get(opts, :seed, 1), 7, 11})

  @impl true
  def decide(%{"kind" => kind} = d, _view, rand) do
    options = d["options"] || []
    {min, max} = {d["min"] || 0, d["max"] || length(options)}

    case kind do
      k when k in ["mulligan", "confirm"] ->
        {x, rand} = :rand.uniform_s(rand)
        {x < 0.5, rand}

      "priority" ->
        {i, rand} = :rand.uniform_s(length(options), rand)
        {Enum.at(options, i - 1)["id"], rand}

      "choose_spell" ->
        {i, rand} = :rand.uniform_s(length(options), rand)
        {Enum.at(options, i - 1)["id"], rand}

      # Exact tapping and lethal-first damage need real search; leave them to Forge.
      k when k in ["pay_mana", "damage_assignment"] ->
        {:forge, rand}

      "x_value" ->
        {i, rand} = :rand.uniform_s(max - min + 1, rand)
        {min + i - 1, rand}

      "attack" ->
        # Each possible attacker attacks with probability 1/2, at the first defender it may attack.
        Enum.flat_map_reduce(options, rand, fn o, r ->
          {x, r} = :rand.uniform_s(r)
          defender = List.first(o["defenders"] || [])

          if x < 0.5 and defender,
            do: {[%{attacker: o["id"], defender: defender}], r},
            else: {[], r}
        end)

      "block" ->
        Enum.flat_map_reduce(options, rand, fn o, r ->
          {x, r} = :rand.uniform_s(r)
          attackers = o["can_block"] || []

          if x < 0.5 and attackers != [] do
            {i, r} = :rand.uniform_s(length(attackers), r)
            {[%{blocker: o["id"], attacker: Enum.at(attackers, i - 1)}], r}
          else
            {[], r}
          end
        end)

      "scry" ->
        split(options, rand, "bottom")

      "surveil" ->
        split(options, rand, "graveyard")

      _ ->
        # targets, choose_cards, bottom, mode, trigger_order (min = max = all: a permutation)
        {n, rand} = :rand.uniform_s(max(max - min + 1, 1), rand)
        {picked, rand} = sample(options, min + n - 1, rand)
        {Enum.map(picked, & &1["id"]), rand}
    end
  end

  defp split(options, rand, other) do
    {flags, rand} = Enum.map_reduce(options, rand, fn _, r -> :rand.uniform_s(r) end)
    {top, rest} = options |> Enum.zip(flags) |> Enum.split_with(fn {_, x} -> x < 0.5 end)

    {%{"top" => Enum.map(top, &elem(&1, 0)["id"]), other => Enum.map(rest, &elem(&1, 0)["id"])},
     rand}
  end

  defp sample(options, n, rand) do
    {keyed, rand} =
      Enum.map_reduce(options, rand, fn o, r ->
        {x, r} = :rand.uniform_s(r)
        {{x, o}, r}
      end)

    {keyed |> Enum.sort() |> Enum.take(n) |> Enum.map(&elem(&1, 1)), rand}
  end
end

defmodule DeckManager.Play.Policy.Mulligan do
  @moduledoc """
  Keep or mulligan with the learned model (`ml/play/mulligan.py`): keeps a
  hand when a strong 17Lands player would likely keep it, judged against the
  player's own decklist. Unlike Forge's hand score, it checks that the lands
  can cast the spells.
  """
  @behaviour DeckManager.Play.Policy

  alias DeckManager.Play.Models

  @impl true
  def init(opts), do: %{deck: Keyword.get(opts, :deck, %{})}

  @impl true
  def decide(%{"kind" => "mulligan", "context" => ctx}, view, state) do
    hand = Enum.map(view["me"]["hand"], & &1["name"])

    [{keep, _p}] =
      Models.mulligan([
        %{hand: hand, deck: state.deck, on_play: ctx["on_play"], mulligans: ctx["mulligans"]}
      ])

    {keep, state}
  end

  def decide(_decision, _view, state), do: {:forge, state}
end
