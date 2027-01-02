defmodule Doppelgang.Agents.EveryChoiceTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Decision, Determinize, Object}
  alias Doppelgang.Agents.{Learn, Lessons, Rules, Student}

  @deck List.duplicate("Forest", 20) ++
          List.duplicate("Grizzly Bears", 10) ++ List.duplicate("Llanowar Elves", 10)

  # A network for one kind of choice that likes options by one input.
  defp keen(piece, name, weight) do
    nets = Student.widen(%{})
    net = Doppelgang.Net.unpack(nets[piece])
    at = Enum.find_index(Student.names(), &(&1 == name))
    row = List.replace_at(List.duplicate(0.0, length(Student.names())), at, 1.0)
    net = %{net | w1: [row | tl(net.w1)], w2: [weight | tl(net.w2)]}
    Map.put(nets, piece, Doppelgang.Net.pack(net))
  end

  test "a guess of the hidden cards has the cards a search found under their own ids" do
    s = Doppelgang.new([@deck, @deck], seed: 3)
    found = s.players[0].library |> Enum.uniq_by(& &1.card.name)
    view = s |> Doppelgang.view(0) |> Map.put(:shown, found)
    {guess, _} = Determinize.sample(view, %{0 => @deck, 1 => @deck}, :rand.seed_s(:exsss, 1))
    ids = for o <- guess.players[0].library ++ guess.players[0].hand, do: {o.id, o.card.name}
    assert Enum.uniq_by(ids, &elem(&1, 0)) == ids
    for o <- found, o in s.players[0].library, do: assert({o.id, o.card.name} in ids)
  end

  test "cards looked at on top of a library are on top of it in the guess, and a revealed hand is that hand" do
    {s, _, _} = Doppelgang.Scenario.start([@deck, @deck])

    guess = fn shown, as ->
      view = s |> Doppelgang.view(0) |> Map.merge(%{shown: shown, shown_as: as})
      {guess, _} = Determinize.sample(view, %{0 => @deck, 1 => @deck}, :rand.seed_s(:exsss, 1))
      for {_, p} <- guess.players, do: assert(length(p.hand) == 7 and length(p.library) == 33)
      guess
    end

    top = Enum.take(s.players[0].library, 3)
    assert Enum.take(guess.(top, :top).players[0].library, 3) == top
    assert guess.(s.players[1].hand, :hand).players[1].hand == s.players[1].hand
    # One everybody sees already isn't dealt again.
    assert guess.([hd(s.players[0].hand)], :top).players[0].hand == s.players[0].hand
  end

  test "a choice no rule judges is ranked by the deck's own network" do
    s = Doppelgang.new([@deck, @deck], seed: 3)
    view = Doppelgang.view(s, 0) |> Map.put(:deciding, :search)
    card = fn id, name -> %Object{id: id, card: Card.get(name), owner: 0, controller: 0} end
    view = Map.put(view, :shown, [card.(901, "Forest"), card.(902, "Grizzly Bears")])

    likes = fn nets, id -> Student.liking(%{student: nets}, :choice, view, {:search, id}) end
    creatures = keen(:choice, "creature", 5.0)
    assert likes.(creatures, 902) > likes.(creatures, 901)
    lands = keen(:choice, "creature", -5.0)
    assert likes.(lands, 902) < likes.(lands, 901)
  end

  test "an imagined player has only its rules" do
    view = Doppelgang.view(Doppelgang.new([@deck, @deck], seed: 3), 0)
    may = %Decision{player: 0, kind: :may, options: [:yes, :no], context: %{}}
    assert Learn.other(view, may, :yes, Rules.init(0, deck: @deck, opponent_deck: @deck)) == :yes
  end

  test "what a choice led to is learned from how the game ended" do
    Lessons.init_table()
    view = Doppelgang.view(Doppelgang.new([@deck, @deck], seed: 3), 0) |> Map.put(:deciding, :may)
    keep = fn tag, config -> Lessons.remember(tag, :may, view, :yes, {:no, nil}, config) end
    keep.({{"mine", 1}, :choice}, %{teach_as: {"mine", 1}})
    keep.(:choice, %{})
    Lessons.judge(fn 0 -> 1.0 end)

    assert [{_, row, {:end, :may, 1.0, nil}}] = Lessons.drain(1)
    at = 4 * Enum.find_index(Student.names(), &(&1 == "yes"))
    assert <<1.0::float-32-native>> = binary_part(Doppelgang.Agents.Lessons.plain(row), at, 4)
  end
end
