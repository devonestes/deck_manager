defmodule Doppelgang.Agents.EveryChoiceTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Decision, Determinize, Object}
  alias Doppelgang.Agents.{Learn, Rules, Student}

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

  test "a choice no rule judges is ranked by the deck's own network" do
    s = Doppelgang.new([@deck, @deck], seed: 3)
    view = Doppelgang.view(s, 0) |> Map.put(:deciding, :search)
    card = fn id, name -> %Object{id: id, card: Card.get(name), owner: 0, controller: 0} end
    view = Map.put(view, :shown, [card.(901, "Forest"), card.(902, "Grizzly Bears")])

    likes = fn nets, id -> Student.liking(%{student: nets}, view, {:search, id}) end
    creatures = keen(:choice, "creature", 5.0)
    assert likes.(creatures, 902) > likes.(creatures, 901)
    lands = keen(:choice, "creature", -5.0)
    assert likes.(lands, 902) < likes.(lands, 901)
  end

  test "combat, targets and payments keep their own ways, and an imagined player only its rules" do
    config = Rules.init(0, deck: @deck, opponent_deck: @deck, learn: true)
    view = Doppelgang.view(Doppelgang.new([@deck, @deck], seed: 3), 0)
    pay = %Decision{player: 0, kind: :pay, options: [{:pay, :G}, {:pay, :C}], context: %{}}
    assert Learn.other(view, pay, {:pay, :G}, config) == {:pay, :G}
    may = %Decision{player: 0, kind: :may, options: [:yes, :no], context: %{}}
    assert Learn.other(view, may, :yes, Rules.init(0, deck: @deck, opponent_deck: @deck)) == :yes
  end

  test "what a choice led to is learned from how the game ended" do
    Student.init_table()
    view = Doppelgang.view(Doppelgang.new([@deck, @deck], seed: 3), 0) |> Map.put(:deciding, :may)
    Student.remember({"mine", :choice}, view, :yes, :no, %{teach_as: "mine"})
    Student.remember(:choice, view, :no, :no, %{})
    Student.judge(fn 0 -> 1.0 end)

    assert [{{"mine", :choice}, row, 1.0}] =
             Student.drain() |> Enum.filter(&match?({{"mine", _}, _, _}, &1))

    assert Enum.at(row, Enum.find_index(Student.names(), &(&1 == "yes"))) == 1.0
  end
end
