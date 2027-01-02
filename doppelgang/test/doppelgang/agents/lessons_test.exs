defmodule Doppelgang.Agents.LessonsTest do
  # (One table of lessons for the whole VM.)
  use ExUnit.Case, async: false

  import Doppelgang.Scenario

  alias Doppelgang.Agents.{Chooser, Consider, Lessons, Rules, Student}
  alias Doppelgang.{Net, PlayFit, WholeDeck}

  @deck Enum.flat_map(1..20, fn _ -> ["Forest", "Grizzly Bears"] end)
  @names Student.names()

  defp at(name), do: Enum.find_index(@names, &(&1 == name))

  # Packed inputs, all 0 but those given.
  defp x(given), do: Net.floats(for name <- @names, do: Map.get(given, name, 0.0) * 1.0)

  # A network that likes options by one input.
  defp keen(piece, name, weight, more \\ %{}) do
    nets = Student.widen(%{})
    net = Net.unpack(nets[piece])
    row = List.replace_at(List.duplicate(0.0, length(@names)), at(name), 1.0)
    net = Net.pack(%{net | w1: [row | tl(net.w1)], w2: [weight | tl(net.w2)]})

    %{
      columns: [0],
      mean: [0.0],
      sd: [1.0],
      weights: [0.0, 0.0],
      student: Map.put(nets, piece, Map.merge(net, more))
    }
  end

  test "lessons of games without a draft: whole games are held out, and the rest teach" do
    rows =
      for game <- 1..40, n <- 1..5, option <- 1..2 do
        {:choice, x(%{"worth" => option / 10, "turn" => game + n / 10}),
         {:look, {:priority, {game, n}}, option / 10, nil, option == 1}}
      end

    labels = Lessons.labels(rows)
    assert length(labels) == length(rows)
    assert labels |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> length() == 40
    {held, taught} = Enum.split_with(labels, &WholeDeck.held?(elem(&1, 0)))
    assert held != [] and length(taught) > length(held)

    # Everything held out: nothing is learned, and nothing breaks.
    all = for {piece, x, _} <- rows, do: {piece, x, 0.5, true}
    assert Student.train(all, 10) == %{}
  end

  defp attacking(mine) do
    {s, me, _} = start([@deck, @deck])
    s = pass_until(s, at(3, :main1))
    {ids, s} = Enum.map_reduce(mine, s, &put(&2, me, &1))
    {pass_until(s, &(&1.turn == 3 and decision(&1).kind == :attack)), me, ids}
  end

  # Decisions between two: the one with the higher "power" is worth 0.1 more, the bot took the other (or the better one).
  defp decisions(kind, count, took_worse?) do
    for pod <- 1..count, {power, deep} <- [{1.0, 0.55}, {-1.0, 0.45}] do
      now = power < 0 == took_worse?

      {pod, :choice, x(%{"power" => power, "turn" => rem(pod, 9) / 9}),
       {:look, {kind, pod}, deep, 0.5, now}}
    end
  end

  test "every kind of choice gives lessons in a game, payments and attacks too, and a game's end judges them" do
    Lessons.init_table()
    Lessons.drain()
    tag = fn p -> {{"deck #{p}", 7}, :x} |> elem(0) end
    bot = [learn: true, play_horizon: :their_turn, teach_rate: 0.5, teach_worlds: 2, vary: 0.1]

    deck =
      List.duplicate("Forest", 12) ++
        List.duplicate("Mountain", 12) ++
        List.duplicate("Grizzly Bears", 10) ++ List.duplicate("Lightning Bolt", 6)

    Doppelgang.Game.play(
      [deck, deck],
      [{Rules, bot ++ [teach_as: tag.(0)]}, {Rules, bot ++ [teach_as: tag.(1)]}],
      seed: 5
    )

    Lessons.judge(&(&1 * 1.0))
    labels = for {{{_, pod}, piece}, x, says} <- Lessons.drain(7), do: {pod, piece, x, says}
    groups = Lessons.groups(labels)

    for kind <- [:priority, :attack, :pay, :target],
        do: assert(Enum.any?(groups, &(&1.kind == kind)), "#{kind}")

    assert Enum.all?(groups, &(Enum.count(&1.options, fn o -> o.now end) <= 1))
    assert Enum.any?(labels, &match?({_, _, _, {:end, _, _, _}}, &1))
    # A turn of training reads them, kept as it keeps them.
    kept =
      PlayFit.keep([], %{
        "deck" => for({pod, piece, x, says} <- labels, do: {piece, x, says, pod})
      })

    assert kept["deck"].labels == labels
    assert is_list(Lessons.missed(labels))
    assert %{choice: _, attack: _} = PlayFit.rankers(Student.widen(%{}), labels)
    # Every input is there, in four bytes.
    assert Enum.all?(labels, fn {_, _, x, _} ->
             byte_size(Lessons.plain(x)) == 4 * length(@names)
           end)
  end

  test "lessons of before have shorter inputs and only a value: what belongs together is told by the position" do
    before = at("number")
    old = fn power, turn -> binary_part(x(%{"power" => power, "turn" => turn}), 0, 4 * before) end

    labels = [
      {3, :target, old.(1, 2), 0.6},
      {3, :target, old.(2, 2), 0.5},
      {3, :target, old.(1, 4), 0.4},
      {3, :choice, old.(1, 5), 1.0}
    ]

    assert [%{kind: nil, piece: :target, options: [_, _] = options}] = Lessons.groups(labels)
    assert Enum.all?(options, &(byte_size(&1.x) == 4 * length(@names)))
    rows = Lessons.rows(Lessons.groups(labels), labels, fn _ -> false end)
    assert [low, high] = rows |> Enum.map(&elem(&1, 2)) |> Enum.sort()
    assert_in_delta high - 0.5, 0.5 - low, 1.0e-6
  end

  test "a network leads what it chose better than the bot, and only that" do
    net = keen(:choice, "power", 0.2).student.choice |> Map.put(:centred, true)

    groups =
      Lessons.groups(
        decisions(:sacrifice, 40, true) ++
          decisions(:search, 40, false) ++ decisions(:dig, 10, true)
      )

    assert %{sacrifice: how} = leads = Lessons.leads(net, groups)
    assert Map.keys(leads) == [:sacrifice]
    assert_in_delta how.gain, 0.1, 1.0e-6
    assert how.decisions == 40 and how.gap != nil
    # No worse is enough to go on leading.
    assert %{search: _} = Lessons.leads(net, groups, %{search: how})
  end

  test "prices begin where they were put by hand, and results move them" do
    assert %{games: 0, against: 1.0, costs: costs} = Lessons.prices([])
    assert costs == [0.1, 0.24, 0.04, 0.08, 0.05, -0.04]

    # Won half of the time where the looks said 0.6, each time something that could wait was cast: a price of 0.1, not 0.04.
    early = x(%{"could_wait" => 1.0, "prior" => 1.0})
    waited = x(%{"prior" => 1.0})

    ends = fn n ->
      for i <- 1..n,
          {x, v} <- [{early, 0.6}, {waited, 0.5}],
          do: {i, :priority, x, {:end, :priority, rem(i, 2) * 1.0, v}}
    end

    few = Lessons.prices(ends.(10)).costs |> Enum.at(2)
    many = Lessons.prices(ends.(20_000)).costs |> Enum.at(2)
    assert few < 0.05 and few > 0.04 - 1.0e-6
    assert_in_delta many, 0.1, 0.01

    # What an option is worth is less its price, and less for going another way than the rules.
    groups =
      Lessons.groups([
        {1, :priority, early, {:look, {:priority, 1}, 0.5, 0.5, true}},
        {1, :priority, x(%{}), {:look, {:priority, 1}, 0.5, 0.5, false}}
      ])

    assert [%{options: options}] = Lessons.priced(groups, Lessons.prices([]))
    assert options |> Enum.map(&Float.round(&1.deep, 4)) |> Enum.sort() == [0.46, 0.46]
  end

  test "a game in which much was imagined looks into less, a new one not" do
    {s, me, _} = attacking(["Grizzly Bears"])
    view = Doppelgang.view(s, me)
    assert Consider.looks(view, 6) == 6
    Process.put({Consider, :work}, {view.turn, 18_000_000})
    assert Consider.looks(view, 6) == 2
    Process.put({Consider, :work}, {view.turn, 900_000_000})
    assert Consider.looks(view, 6) == 1
    Process.put({Consider, :work}, {view.turn + 5, 900_000_000})
    assert Consider.looks(view, 6) == 6
  end

  test "from nothing to leading: lessons, a fit, and what was held out" do
    labels = decisions(:sacrifice, 1200, true)
    nets = PlayFit.rankers(Student.widen(%{}), labels)
    assert %{leads: %{sacrifice: %{gain: gain}}, centred: true} = nets.choice
    assert gain > 0.05
    # The other networks are as they were.
    assert nets.target == Student.widen(%{}).target
    assert Enum.any?(1..1200, &WholeDeck.held?/1)
  end

  test "an attack is the mean of its creatures, how many they are and what the whole would cost" do
    {s, me, [bears, drake]} = attacking(["Grizzly Bears", "Wind Drake"])

    view =
      s
      |> Doppelgang.view(me)
      |> Map.merge(%{
        asked: %{kind: :attack},
        costs: fn {:plan, p} -> [length(p) / 2, 0, 0, 0, 0, 0] end
      })

    row = fn pieces ->
      @names |> Enum.zip(Student.features(view, {:plan, pieces}, false)) |> Map.new()
    end

    {both, none} = {row.([{:attack, bears}, {:attack, drake}]), row.([])}
    assert_in_delta both["option has: flying"], 0.5, 1.0e-6

    assert both["pieces"] == 0.4 and both["is_attack"] == 1.0 and
             both["risks_the_swing_back"] == 1.0

    assert none["pieces"] == 0.0 and none["known"] == 0.0 and none["risks_the_swing_back"] == 0.0
    assert both["my_power"] == none["my_power"]
  end

  test "where the network leads its favourite is made, whatever the rules propose, and hopeless plans aren't looked into" do
    {s, me, [_, _]} = attacking(["Grizzly Bears", "Wind Drake"])
    view = Doppelgang.view(s, me)
    opts = [deck: ["Grizzly Bears", "Wind Drake" | @deck], opponent_deck: @deck, learn: true]
    config = &Rules.init(me, opts ++ [consider_model: &1])

    # The value model finds every position alike: untaught, the rules' attack is made.
    homely = keen(:attack, "pieces", -5.0)

    assert {{:attack, _}, %{attack: {3, [_, _]}}} =
             Rules.choose(view, decision(s), config.(homely))

    leads = %{centred: true, leads: %{attack: %{weight: 1.0, gap: 0.02}}}

    assert {:done, %{attack: {3, []}}} =
             Rules.choose(view, decision(s), config.(keen(:attack, "pieces", -5.0, leads)))
  end

  test "a share of all decisions is drawn by lot, the better ones with the better chance" do
    {s, me, _} = attacking(["Grizzly Bears"])
    view = Doppelgang.view(s, me)
    scored = [{:a, 0.5}, {:b, 0.45}, {:c, 0.0}]
    draws = for i <- 1..2000, do: Chooser.varied(scored, %{vary: 0.5}, %{view | next_id: i}, 3)
    counts = Enum.frequencies(draws)
    assert_in_delta counts[nil], 1000, 120
    assert counts[:a] > counts[:b] and counts[:b] > Map.get(counts, :c, 0)
    assert Chooser.varied(scored, %{}, view, 3) == nil
  end
end
