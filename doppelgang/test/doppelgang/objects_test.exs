defmodule Doppelgang.ObjectsTest do
  use ExUnit.Case, async: true

  import Doppelgang.Scenario

  alias Doppelgang.{
    Card,
    InputAudit,
    Native,
    Net,
    ObjectNet,
    Objects,
    PlayFit,
    State,
    Value,
    Worth
  }

  alias Doppelgang.Agents.{Learn, Lessons, Student}
  alias Doppelgang.Native.Plain

  defp main, do: start() |> then(fn {s, me, them} -> {pass_until(s, at(3, :main1)), me, them} end)
  defp seen(s, me), do: s |> Objects.position(me) |> Objects.pack()

  # The facts now of the one permanent `id` there is of `name`.
  defp of_it(s, me, id) do
    alone = %{s | battlefield: [State.permanent(s, id)]}
    [{_, 1, _, _, now} | _] = Objects.position(alone, me)
    now
  end

  defp change(s, id, fields), do: State.update_permanent(s, id, &struct(&1, fields))

  # A position network that reads objects, with something to say of every fact.
  defp reading(net, kind, seed \\ 3) do
    own = ObjectNet.fresh(kind)

    random = fn n, spread ->
      for(
        i <- 1..n,
        into: <<>>,
        do: <<spread * (:erlang.phash2({seed, i}, 2001) - 1000) / 1000::float-32-native>>
      )
    end

    pools = (length(Objects.groups(kind)) + 2) * own.units

    w = Net.units(net) * pools

    Map.put(net, :objects, %{
      own
      | embed: random.(Objects.width() * own.units, 0.3),
        bias: random.(own.units, 0.1),
        w: random.(w, 0.1)
    })
  end

  defp small(names, units) do
    random = fn n ->
      for(
        i <- 1..n,
        into: <<>>,
        do: <<(:erlang.phash2({i, n}, 2001) - 1000) / 20_000::float-32-native>>
      )
    end

    k = length(names)

    %{
      Doppelgang.Widen.fresh(names, units)
      | w1: random.(k * units),
        w2: random.(units),
        sd: :binary.copy(<<20.0::float-32-native>>, k)
    }
    |> Map.put(:clip, 10.0)
  end

  test "boards that come to the same totals are told apart" do
    {s, me, _} = main()
    {a, s} = put(s, me, "Grizzly Bears")
    {b, s} = put(s, me, "Grizzly Bears")
    # Which of two alike carries the damage and which is tapped: the same sums either way.
    one = s |> change(a, tapped: true, damage: 1) |> change(b, tapped: false)
    other = s |> change(a, tapped: true) |> change(b, tapped: false, damage: 1)
    totals = &Map.new(Enum.zip(Value.names(), Value.features(&1, me)))
    told = for {name, x} <- totals.(one), totals.(other)[name] != x, do: name
    # (Nothing but guesses at combat tells.)
    assert told == []
    assert seen(one, me) != seen(other, me)

    net = Value.names() |> small(8) |> Map.put(:kind, :mlp)
    assert Value.chance(net, one, me) == Value.chance(net, other, me)
    net = reading(net, :position)
    assert Value.chance(net, one, me) != Value.chance(net, other, me)
  end

  test "a permanent with few and with many counters differ, by how far its next step is and by what it has then" do
    {s, me, _} = main()
    {ship, s} = put(s, me, "Class-F Shuttlecraft")
    at = &of_it(change(s, ship, counters: %{charge: &1}), me, ship)
    assert Enum.uniq(for n <- 0..8, do: at.(n)) |> length() == 9
    # Beyond its last step it is a creature with the keywords; before, they are what it will have.
    facts = fn n -> for <<p::16-native, _::16 <- at.(n)>>, do: p end
    place = &:erlang.phash2(&1, 2048)
    assert place.({:then, :flying}) in facts.(2) and place.({:has, :flying}) not in facts.(2)
    assert place.({:has, :flying}) in facts.(7) and place.({:then, :flying}) not in facts.(7)
  end

  test "growing until the end of the turn and for good differ" do
    {s, me, _} = main()
    {bears, s} = put(s, me, "Grizzly Bears")
    turn = State.add_effect(s, bears, %{power: 2, toughness: 2})
    good = State.add_effect(s, bears, %{power: 2, toughness: 2, until: :indefinite})
    counters = change(s, bears, counters: %{p1p1: 2})

    assert [turn, good, counters, s] |> Enum.map(&of_it(&1, me, bears)) |> Enum.uniq() |> length() ==
             4
  end

  test "which cards the opponent holds changes nothing a player reads; what was shown does" do
    {s, me, them} = main()
    s = Worth.put(s, for(p <- [me, them], do: {p, [deck: names(s, p)]}))
    {_, s} = put(s, me, "Grizzly Bears")
    s = State.update_player(s, them, fn p -> %{p | library: mixed(p.library)} end)
    player = State.player(s, them)
    # Another hand of the same deck.
    {[h | hand], [l | library]} =
      {player.hand, Enum.sort_by(player.library, &(&1.card.name == hd(player.hand).card.name))}

    assert h.card.name != l.card.name

    other =
      State.update_player(
        s,
        them,
        &%{&1 | hand: [%{h | card: l.card} | hand], library: [%{l | card: h.card} | library]}
      )

    assert seen(s, me) == seen(other, me)

    view = &Learn.asking(Doppelgang.view(&1, me), :priority, %{})

    for o <- decision(s).options,
        do: assert(Student.objects(view.(s), o) == Student.objects(view.(other), o))

    # Its owner reads it.
    assert seen(s, them) != seen(other, them)

    shown = State.event(s, {:reveal, them, Enum.map(player.hand, & &1.card.name)})
    assert seen(shown, me) != seen(s, me)
  end

  defp names(s, p),
    do: with(x <- State.player(s, p), do: for(o <- x.hand ++ x.library, do: o.card.name))

  # (Some other cards among them: a deck in which a hand can be another.)
  defp mixed(library) do
    for {o, i} <- Enum.with_index(library),
        do: if(rem(i, 2) == 0, do: %{o | card: Card.get("Grizzly Bears")}, else: o)
  end

  test "a whole game's positions say nothing a player's view of them doesn't" do
    deck =
      List.duplicate("Forest", 17) ++
        for(n <- ["Grizzly Bears", "Llanowar Elves", "Colossal Dreadmaw"], _ <- 1..8, do: n)

    states = InputAudit.positions([deck, Enum.take(deck, 40)], 1, 5) |> Enum.take_every(7)
    assert length(states) > 10

    for s <- states, p <- [0, 1] do
      assert Enum.sort(Objects.position(s, p)) ==
               Enum.sort(Objects.position(Doppelgang.view(s, p), p))
    end
  end

  test "a face-down permanent is a secret: whatever it is, the other player reads the same" do
    {s, me, them} = main()
    {id, s} = put(s, them, "Grizzly Bears")

    down = fn name ->
      change(s, id,
        card: %{
          Card.unknown()
          | power: 2,
            toughness: 2,
            types: [:creature],
            original: Card.get(name)
        }
      )
    end

    [a, b] = [down.("Grizzly Bears"), down.("Colossal Dreadmaw")]
    assert of_it(a, me, id) == of_it(b, me, id)
    assert of_it(a, them, id) != of_it(b, them, id)
  end

  # These two fail when the engine knows something the networks aren't told: a new field, effect or wording is looked at
  # from the day it exists. What fails here belongs in `Objects`, or in `Objects.unread/0` with a reason a person accepts.
  test "every field, every part of an effect and every term of every card in the engine is read, or said not to be with its reason" do
    found = InputAudit.of(:trk, games: 2, readers: [:objects], cards: :known)
    assert for(e <- found.fields, not e.objects, e.why == nil, do: {e.what, e.name}) == []
    # (Which object an effect comes from: what it does is read at what it does it to.)
    assert for(e <- found.effects, not e.objects, do: e.name) -- [:source] == []
    assert for(e <- found.terms, not e.objects, do: {e.what, e.name}) == []
    # What is said not to be read is there.
    for {module, fields} <- Objects.unread(),
        {field, _} <- fields,
        do: assert(is_map_key(struct(module), field))

    assert InputAudit.text(found) =~ "Read by nothing"
  end

  test "no two cards in the engine that do different things are read as the same" do
    alike =
      Card.known()
      |> Enum.map(&Card.get/1)
      |> Enum.group_by(&Objects.card/1)
      |> Enum.filter(fn {_, cards} -> cards |> Enum.uniq_by(&does/1) |> length() > 1 end)
      |> Enum.map(fn {_, cards} -> Enum.map(cards, & &1.name) end)

    assert alike == []
  end

  # All a card does: itself without its name and its printed wording, and its other faces likewise.
  defp does(%Card{} = card) do
    faces =
      for field <- [:back, :spell_face, :modal_face],
          name when is_binary(name) <- [name_of(Map.get(card, field))],
          Card.known?(name),
          do: does(%{Card.get_any(name) | back: nil, spell_face: nil, modal_face: nil})

    plain =
      card
      |> Map.from_struct()
      |> Map.drop([:name, :original, :whole, :text, :back, :spell_face, :modal_face])

    {wordless(plain, card.name), faces}
  end

  defp name_of({_, name}), do: name
  defp name_of(name), do: name

  defp wordless(%_{} = struct, name), do: struct |> Map.from_struct() |> wordless(name)

  defp wordless(%{} = map, name),
    do: map |> Map.delete(:text) |> Map.new(fn {k, v} -> {k, wordless(v, name)} end)

  defp wordless(list, name) when is_list(list), do: Enum.map(list, &wordless(&1, name))

  defp wordless(tuple, name) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> wordless(name) |> List.to_tuple()

  defp wordless(name, name), do: :itself
  defp wordless(other, _name), do: other

  test "what a permanent holds in exile is read at both, and what is phased out is still there" do
    {s, me, them} = main()
    {bears, s} = put(s, me, "Grizzly Bears")
    {maw, s} = put(s, them, "Colossal Dreadmaw")
    [it, gone] = for id <- [bears, maw], do: State.permanent(s, id)
    # (As the engine phases it out: `{its controller, [it and what it wears]}`.)
    out = State.phase_out(s, maw)
    assert [{^them, [_]}] = out.phased_out
    assert seen(out, me) != seen(%{out | phased_out: []}, me)

    exiled = State.update_player(%{s | battlefield: [it]}, them, &%{&1 | exile: [gone]})
    held = %{exiled | exiled_by: %{bears => %{cards: [{them, maw}], until: true}}}
    assert of_it(held, me, bears) != of_it(exiled, me, bears)
    at = &Enum.find(Objects.position(&1, me), fn row -> elem(row, 0) == 7 end)
    assert at.(held) != at.(exiled)
  end

  test "what nobody has thought of yet is read all the same" do
    {s, me, _} = main()
    {bears, s} = put(s, me, "Grizzly Bears")
    card = State.permanent(s, bears).card

    new = %{
      card
      | triggers: [
          %{when: {:phases_of_the_moon, :self}, targets: [], effects: [{:gravitate, 3, :you}]}
        ]
    }

    more = put_in(new.triggers, [%{hd(new.triggers) | effects: [{:gravitate, 4, :you}]}])
    parts = for c <- [card, new, more], do: c |> Objects.card() |> elem(1)
    assert parts |> Enum.uniq() |> length() == 3
    now = &of_it(&1, me, bears)

    odd = [
      change(s, bears, counters: %{moon: 1}),
      change(s, bears, counters: %{moon: 2}),
      change(s, bears, chosen: {:moon, 3})
    ]

    assert [s | odd] |> Enum.map(now) |> Enum.uniq() |> length() == 4
    assert now.(%{s | activated: [{:mooned, bears}]}) != now.(s)
  end

  test "a card's name is nowhere in what is read of it" do
    for name <- ["Grizzly Bears", "Class-F Shuttlecraft", "Llanowar Elves"] do
      card = Card.get(name)

      assert Objects.card(card) ==
               Objects.card(%{card | name: "Somebody Else", text: "other words"})
    end
  end

  test "an ability of a permanent, a mode and a number make an option another" do
    {s, me, _} = main()
    {elf, s} = put(s, me, "Class-F Shuttlecraft")
    view = Learn.asking(Doppelgang.view(s, me), :priority, %{})

    rows =
      for o <- [
            {:activate, elf, 0},
            {:activate, elf, 1},
            {:activate, elf, 5},
            :pass,
            {:x, 1},
            {:x, 2}
          ],
          do: Objects.option(view, o)

    assert length(Enum.uniq(rows)) == 6
  end

  describe "the network" do
    test "the library and Elixir say the same of objects" do
      {s, me, _} = main()
      {_, s} = put(s, me, "Grizzly Bears")
      {_, s} = put(s, me, "Grizzly Bears", tapped: true)
      rows = Objects.position(s, me)
      net = ["a", "b", "c"] |> small(5) |> reading(:position)
      x = [1.0, -2.0, 0.5]
      a = ObjectNet.says(net, x, rows)

      <<many::float-32-native, none::float-32-native>> =
        Net.score(net, [Net.floats(x ++ x)], 0, [Objects.pack(rows), <<>>])

      assert_in_delta a, many, 1.0e-4
      assert abs(many - none) > 1.0e-3
      two = [[Objects.pack(Enum.take(rows, 2)), Objects.pack(Enum.drop(rows, 2))]]
      <<split::float-32-native>> = Net.score(net, [Net.floats(x)], 0, two)
      assert_in_delta split, many, 1.0e-4

      o = net.objects
      shape = {3, 5, Objects.width(), o.units, length(Objects.groups(:position)), 2}
      numbers = {net.mean, net.sd, net.w1, net.b1, net.w2, Net.floats([net.b2])}
      scales = Objects.scales() |> Enum.take(elem(shape, 4)) |> Net.floats()

      assert_in_delta a,
                      Plain.set_says(
                        x,
                        rows,
                        shape,
                        10.0,
                        numbers,
                        {o.embed, o.bias, o.w, scales}
                      ),
                      1.0e-3

      assert Enum.sort(Native.set_cards([Objects.pack(rows)])) ==
               Enum.sort(Plain.set_cards([Objects.pack(rows)]))
    end

    test "broken rows are refused, not read" do
      net = ["a"] |> small(2) |> reading(:position)

      for bad <- [
            <<1, 2, 3>>,
            <<200, 1, 0::16, 0::32>>,
            <<0, 1, 9::16-native, 0::32>>,
            <<0, 1, 1::16-native, 0::32, 60_000::16-native, 0::16>>
          ] do
        assert_raise ArgumentError, fn ->
          Native.set_score(
            {[Net.floats([1.0])], [bad]},
            0,
            [],
            {1, 2, Objects.width(), 32, 17, 2},
            0.0,
            {net.mean, net.sd, net.w1, net.b1, net.w2, Net.floats([0])},
            {net.objects.embed, net.objects.bias, net.objects.w,
             Net.floats(Enum.take(Objects.scales(), 17))}
          )
        end
      end
    end

    test "it learns what no total says, and goes on from what it knew" do
      {s, me, _} = main()
      {a, s} = put(s, me, "Grizzly Bears")
      {b, s} = put(s, me, "Grizzly Bears")
      # Won when the damaged one is the tapped one.
      rows =
        for i <- 1..240 do
          won? = rem(i, 2) == 0

          s =
            s
            |> change(a, tapped: true, damage: if(won?, do: 1, else: 0))
            |> change(b, damage: if(won?, do: 0, else: 1))

          {[:erlang.phash2(i, 7) / 7], won?, seen(s, me)}
        end

      {held, taught} = Enum.split(rows, 60)
      pack = fn rows -> Value.pack(rows) end
      {x, y} = {fn p -> {[p.x], 0} end, & &1.y}
      {taught, held} = {pack.(taught), pack.(held)}
      start = ["a"] |> small(16) |> Map.delete(:names)

      fit = fn start, blobs, held_blobs ->
        Value.MLP.fit(x.(taught), y.(taught),
          start: start,
          rate: 0.01,
          epochs: 200,
          validation: {x.(held), y.(held)},
          objects: blobs && {blobs, held_blobs, :position}
        )
      end

      loss = fn net -> Value.evaluate(net, held).log_loss end
      plain = fit.(start, nil, nil)
      refute ObjectNet.on?(plain)
      assert loss.(plain) > 0.68
      net = fit.(start, Value.blobs(taught), Value.blobs(held))
      assert ObjectNet.on?(net)
      assert loss.(net) < 0.25
      # Rows without objects teach the plain part alone.
      refute ObjectNet.on?(fit.(start, List.duplicate(<<>>, 180), List.duplicate(<<>>, 60)))

      # In a file, averaged, and with more units: what it was.
      path = Path.join(System.tmp_dir!(), "objects_#{System.unique_integer([:positive])}.etf")
      Net.write(path, net)
      assert Net.read!(path) == net
      File.rm!(path)
      assert_in_delta loss.(Value.average([net, net])), loss.(net), 1.0e-3

      wide =
        net
        |> Map.put(:names, ["a"])
        |> Doppelgang.Widen.lists(["a"], 24)
        |> ObjectNet.widen(:position)
        |> Map.delete(:names)

      assert Net.units(wide) == 24
      assert_in_delta loss.(wide), loss.(net), 1.0e-4
    end

    test "networks from before say what they said, and nobody works out the objects" do
      {s, me, _} = main()
      {_, s} = put(s, me, "Grizzly Bears")
      old = Value.names() |> small(8) |> Map.put(:kind, :mlp)
      now = ObjectNet.widen(old, :position)
      refute ObjectNet.on?(now)
      assert Value.chance(old, s, me) == Value.chance(now, s, me)

      view = Learn.asking(Doppelgang.view(s, me), :priority, %{})
      options = decision(s).options
      student = small(Student.names(), 8)

      says = fn net ->
        Student.likings(%{student: %{priority: net}}, :priority, view, options, :pass)
      end

      assert says.(student) == says.(ObjectNet.widen(student, :option))
      assert says.(reading(student, :option)) != says.(student)
      # One of other facts than today's begins anew.
      stale = reading(old, :position)
      stale = put_in(stale.objects.version, 0)
      assert Value.chance(stale, s, me) == Value.chance(old, s, me)
      assert ObjectNet.widen(stale, :position).objects.w == nil
    end

    test "a new network reads no formula of people's" do
      rows =
        for i <- 1..80,
            do:
              {for(j <- 1..length(Value.names()), do: :erlang.phash2({i, j}, 9) / 3),
               rem(i, 3) == 0}

      net = Value.train(rows, model: :mlp, hidden: 4, epochs: 2)
      places = for {n, i} <- Enum.with_index(Value.names()), n in Value.formula_names(), do: i
      assert length(places) > 20 and Enum.all?(Value.formula_names(), &(&1 in Value.names()))
      assert Enum.all?(Student.formula_names(), &(&1 in Student.names()))
      x = List.duplicate(1.0, length(Value.names()))
      other = for {v, i} <- Enum.with_index(x), do: if(i in places, do: 50.0, else: v)
      assert Value.predict(net, x) == Value.predict(net, other)
      # Nor after it has gone on.
      on = Value.train(rows, model: :mlp, start: net, epochs: 2)
      assert Value.predict(on, x) == Value.predict(on, other)
      assert Value.predict(on, x) != Value.predict(on, List.replace_at(x, 0, 5.0))
    end
  end

  test "games are kept with their objects, and with what their cards say" do
    {s, me, _} = main()
    {_, s} = put(s, me, "Grizzly Bears")
    rows = for i <- 1..7, do: {[i * 1.0, 2.0], true, seen(change_life(s, me, i), me)}
    pack = Value.pack(rows)
    view = Learn.asking(Doppelgang.view(s, me), :priority, %{})
    {board, own} = Student.objects(view, :pass)

    label =
      {:priority, {Student.features(view, :pass, true), Objects.pack(board), Objects.pack(own)},
       0.6, 5}

    %{1 => kept} = PlayFit.keep([{5, [{1, pack}]}], %{1 => [label]})
    [{5, thin}] = kept.packs
    assert thin.n == 3 and thin.objects == for(i <- [0, 3, 6], do: rows |> Enum.at(i) |> elem(2))
    assert [{5, :priority, {x, _, _} = row, 0.6}] = kept.labels
    assert is_binary(x) and Lessons.today(row) == row
    assert [_, _] = Lessons.blobs(row)

    assert map_size(kept.cards) > 1 and
             Enum.all?(kept.cards, fn {hash, part} -> Objects.card_of(hash) == part end)

    # Those from before, among them: nothing is known of their objects.
    old = Value.halved(Value.pack([{[1.0, 2.0], false}]))
    both = Value.join([thin, old])
    assert Value.blobs(both) == thin.objects ++ [<<>>]
    assert Value.blobs(Value.join([old, old])) == [<<>>, <<>>]
    assert PlayFit.known(%{1 => kept, 2 => %{packs: [], labels: []}})[1] == kept
  end

  defp change_life(s, p, n), do: State.update_player(s, p, &%{&1 | life: n})
end
