defmodule Doppelgang.Agents.Student do
  @moduledoc """
  Expert iteration for the scored choices: a deeper search teaches small networks that rank
  options from cheap features.

  The teacher is `Doppelgang.Agents.Consider.score/4` with several guesses of the hidden cards
  (`teach_worlds:`, default 6) instead of one, run on a small share of the scored decisions
  of self-play (`teach_rate:`, default 0 = off; the rows go to the ETS table `table/0`, which
  the loop creates). Each row is a kind of choice (`:priority`, `:target`, `:discard`), cheap
  features of the position and the option (`features/4`), and the teacher's chance of winning
  after the option. `train/1` fits one small network per kind; the model keeps them under
  `:student`, and `Doppelgang.Agents.Learn` adds `student_weight:` times how much better the
  student thinks an option is than the average of the options to the search's value, so the
  student is the fast prior and the search the slow teacher.
  """

  alias Doppelgang.{Card, Characteristics}
  alias Doppelgang.Value.MLP

  @table :doppelgang_teacher
  # Rows kept between drains: more than a generation uses, so a run that never drains stays bounded.
  @max_rows 3_000_000

  @doc "The ETS table teacher rows are written to."
  def table, do: @table

  @doc "Creates the table (public, named) if it is missing; returns it."
  def init_table do
    if :ets.whereis(@table) == :undefined,
      do: :ets.new(@table, [:named_table, :public, :bag, write_concurrency: true])

    @table
  end

  @doc "Whether this position's choice is one the teacher labels (a share `teach_rate` of them)."
  def teach?(view, config, salt) do
    rate = Map.get(config, :teach_rate, 0.0)

    rate > 0 and :ets.whereis(@table) != :undefined and
      :erlang.phash2({view.turn, view.next_id, salt, view.player}, 10_000) < rate * 10_000
  end

  @doc "Writes a teacher row per scored `{choice, value}`."
  def record(piece, view, scored, prior) do
    if :ets.info(@table, :size) < @max_rows do
      for {c, v} <- scored do
        :ets.insert(@table, {piece, features(view, c, c == prior), v})
      end
    end

    :ok
  end

  @doc "The student's chance of winning for `choice`, or nil without a student for `piece`."
  def predict(%{student: %{} = student}, piece, view, choice, prior?) do
    case Map.get(student, piece) do
      nil -> nil
      model -> MLP.predict(model, features(view, choice, prior?))
    end
  end

  def predict(_model, _piece, _view, _choice, _prior?), do: nil

  @doc """
  Features of the position and an option: what the option's card or permanent is (mana value,
  size, type, whose), whether it is the rules' choice, and the position's turn, life, hand,
  lands and creatures. 21 numbers.
  """
  def features(view, choice, prior?) do
    obj = object(view, choice)
    me = view.player
    opp = Enum.find(view.order, &(&1 != me))

    own = fn o -> o.controller == me end

    creatures = fn p ->
      Enum.count(view.battlefield, &(&1.controller == p and Card.creature?(&1.card)))
    end

    desc =
      case obj do
        nil ->
          List.duplicate(0.0, 10)

        o ->
          c = o.card

          [
            1.0,
            if(own.(o), do: 1.0, else: 0.0),
            Card.mana_value(c) / 6,
            (Characteristics.power(view, o) || 0) / 6,
            (Characteristics.toughness(view, o) || 0) / 6,
            b(Card.creature?(c)),
            b(Card.instant?(c) or Card.sorcery?(c)),
            b(Card.land?(c)),
            b(Card.artifact?(c) or Card.enchantment?(c)),
            b(Map.get(o, :tapped, false))
          ]
      end

    desc ++
      [
        b(prior?),
        b(choice in [:pass, :done]),
        view.turn / 10,
        view.players[me].life / 20,
        view.players[opp].life / 20,
        length(view.hand) / 7,
        Enum.count(view.battlefield, &(&1.controller == me and Card.land?(&1.card))) / 8,
        creatures.(me) / 6,
        creatures.(opp) / 6,
        b(view.active == me),
        b(view.step in [:declare_blockers, :end])
      ]
  end

  defp b(true), do: 1.0
  defp b(_), do: 0.0

  defp object(view, choice) do
    id =
      case choice do
        {:target, {:permanent, id}} -> id
        {:discard, id} -> id
        {:cast, id} -> id
        {:flashback, id} -> id
        {:cast_with, id, _} -> id
        {:activate, id, _} -> id
        _ -> nil
      end

    id &&
      Enum.find(
        view.hand ++ view.battlefield ++ view.players[view.player].graveyard,
        &(&1.id == id)
      )
  end

  @doc """
  One network per kind of choice from `rows` (`[{piece, features, value}]`), those kinds with
  at least `min` rows: `%{piece => model}`.
  """
  def train(rows, min \\ 400) do
    for {piece, group} <- Enum.group_by(rows, &elem(&1, 0)), length(group) >= min, into: %{} do
      x = Nx.tensor(Enum.map(group, &elem(&1, 1)), type: :f32)
      y = Nx.tensor(Enum.map(group, &elem(&1, 2)), type: :f32)
      {piece, MLP.fit(x, y, hidden: 8, epochs: 25, decay: 0.001)}
    end
  end

  @doc "Every row in the table, then the table emptied."
  def drain do
    rows = for {piece, f, v} <- :ets.tab2list(@table), do: {piece, f, v}
    :ets.delete_all_objects(@table)
    rows
  end
end
