defmodule DoppelgangWeb.LabelsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Object, State}
  alias DoppelgangWeb.Labels

  defp put(s, p, name, attrs \\ []) do
    object =
      struct!(Object, [id: s.next_id, card: Card.get(name), owner: p, controller: p] ++ attrs)

    {object.id, %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}}
  end

  test "attacking a planeswalker and the legend rule have words" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    [first, second] = Enum.sort(s.order)
    {walker, s} = put(s, second, "Vraska, Golgari Queen", counters: %{loyalty: 4})
    {bear, s} = put(s, first, "Grizzly Bears")
    d = %Doppelgang.Decision{player: first, kind: :attack, options: [{:attack, bear, walker}]}

    assert {"Attack Vraska, Golgari Queen with Grizzly Bears", ^bear} =
             Labels.option({:attack, bear, walker}, d, s)

    legend = %Doppelgang.Decision{player: second, kind: :legend_rule, context: %{permanents: []}}
    assert Labels.prompt(legend, s) =~ "legend rule"
  end

  test "a search of another player's zones, Phyrexian mana and given ninjutsu have words" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    card = hd(State.player(s, 1).library)

    d = %Doppelgang.Decision{
      player: 0,
      kind: :search,
      options: [{:search, card.id}, :fail_to_find],
      context: %{found: [card], zones: %{card.id => :library}, player: 1}
    }

    assert Labels.prompt(d, s) =~ "your opponent's graveyard, hand and library"
    assert {"Exile Plains from the library", _} = Labels.option({:search, card.id}, d, s)
    assert {"No more", nil} = Labels.option(:fail_to_find, d, s)

    pay = %Doppelgang.Decision{player: 0, kind: :pay}

    assert {"Pay 2 life for {G/U/P}", nil} =
             Labels.option({:phyrexian, {:hybrid, :G, :U}}, pay, s)

    {_, s} = put(s, 0, "Satoru Umezawa")
    bears = %Object{id: s.next_id, card: Card.get("Grizzly Bears"), owner: 0, controller: 0}
    s = State.update_player(s, 0, &%{&1 | hand: [bears]})
    priority = %Doppelgang.Decision{player: 0, kind: :priority}
    id = bears.id

    assert {"Grizzly Bears from hand: Ninjutsu {2}{U}{B}", ^id} =
             Labels.option({:activate_in_hand, id, 0}, priority, s)
  end

  test "a card cast another way says which, and whether it costs nothing" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    {giant, s} = put(s, 0, "Bonecrusher Giant")

    d = %Doppelgang.Decision{
      player: 0,
      kind: :choose_to_cast,
      options: [{:choose, giant}, {:cast_with, giant, {:free, :adventure}}]
    }

    assert Labels.prompt(d, s) =~ "cast"
    assert {"Cast Bonecrusher Giant", ^giant} = Labels.option({:choose, giant}, d, s)

    assert {"Cast Bonecrusher Giant (Adventure, without paying its mana cost)", ^giant} =
             Labels.option({:cast_with, giant, {:free, :adventure}}, d, s)

    assert {"Cast Bonecrusher Giant (Adventure)", ^giant} =
             Labels.option({:cast_with, giant, {:permitted, :adventure}}, d, s)
  end

  test "a repeating loop offers how many more times" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)

    d = %Doppelgang.Decision{
      player: 0,
      kind: :loop,
      options: [{:loop, 0}, {:loop, 1}, {:loop, 5}]
    }

    assert Labels.prompt(d, s) =~ "repeat"
    assert {"Don't shortcut", nil} = Labels.option({:loop, 0}, d, s)
    assert {"Repeat 1 more time", nil} = Labels.option({:loop, 1}, d, s)
    assert {"Repeat 5 more times", nil} = Labels.option({:loop, 5}, d, s)
  end

  test "scry and surveil choices name the looked-at cards, top first" do
    s =
      Doppelgang.new(
        [
          ["Mulldrifter", "Lightning Bolt", "Grizzly Bears"] ++ List.duplicate("Island", 57),
          List.duplicate("Plains", 60)
        ],
        seed: 1,
        shuffle: false
      )

    me = 0
    [a, b, c | _] = Enum.map(s.players[me].library, & &1.id)
    names = for id <- [a, b, c], do: Enum.find(s.players[me].library, &(&1.id == id)).card.name
    [na, nb, nc] = names
    cards = Enum.take(s.players[me].library, 3)
    scry = %Doppelgang.Decision{player: me, kind: :scry, context: %{cards: cards}}

    assert {"Top: #{na}, then #{nb} · Bottom: #{nc}", nil} ==
             Labels.option({:scry, [a, b], [c]}, scry, s)

    assert Labels.prompt(scry, s) =~ "Scry 3"

    surveil = %{scry | kind: :surveil}

    assert {"Top: #{nc} · Graveyard: #{na}, #{nb}", nil} ==
             Labels.option({:surveil, [c], [a, b]}, surveil, s)
  end

  test "an activated ability reads as its text on the card" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    [first, _] = Enum.sort(s.order)
    {stone, s} = put(s, first, "Mind Stone")
    d = %Doppelgang.Decision{player: first, kind: :priority, options: []}

    assert {"Mind Stone: {1}, {T}, Sacrifice Mind Stone: Draw a card.", ^stone} =
             Labels.option({:activate, stone, 1}, d, s)
  end

  test "removing counters names the counter and the permanent" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    [first, _] = Enum.sort(s.order)
    {initiate, s} = put(s, first, "Hopeful Initiate", counters: %{p1p1: 2})

    # Hopeful Initiate's "Remove two +1/+1 counters from among creatures you control".
    cost = %Doppelgang.Decision{
      player: first,
      kind: :remove_counter_cost,
      options: [{:remove_counter, initiate}],
      context: %{spell: initiate, cost: {:cost, :remove_counter, {:p1p1, :creature}}}
    }

    assert {"Remove a +1/+1 counter from Hopeful Initiate", ^initiate} =
             Labels.option({:remove_counter, initiate}, cost, s)

    assert Labels.prompt(cost, s) =~ "Remove a +1/+1 counter from which permanent"

    # "Remove a counter from this creature", choosing which kind.
    kind = %Doppelgang.Decision{
      player: first,
      kind: :remove_counters_cost,
      options: [{:remove_counters, :p1p1}, {:remove_counters, :stun}],
      context: %{spell: initiate, n: 1}
    }

    assert {"Remove a +1/+1 counter", nil} = Labels.option({:remove_counters, :p1p1}, kind, s)
    assert {"Remove a stun counter", nil} = Labels.option({:remove_counters, :stun}, kind, s)
  end

  test "an ability another permanent gives reads as its text, naming its new owner" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    [first, _] = Enum.sort(s.order)
    {_lurker, s} = put(s, first, "Sanctum Lurker")
    {vraska, s} = put(s, first, "Vraska, Golgari Queen", counters: %{loyalty: 4})
    d = %Doppelgang.Decision{player: first, kind: :priority, options: []}

    # Vraska's own three, then Sanctum Lurker's +2.
    assert {"Vraska, Golgari Queen: [+2]: Vraska, Golgari Queen deals 1 damage to each opponent and you gain 1 life.",
            ^vraska} = Labels.option({:activate, vraska, 3}, d, s)
  end

  test "the cards of a revealed hand are named, and shown with the choice" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    [first, second] = Enum.sort(s.order)
    card = %Object{id: 999, card: Card.get("Lightning Bolt"), owner: second, controller: second}

    d = %Doppelgang.Decision{
      player: first,
      kind: :choose_from_hand,
      options: [{:choose, 999}],
      context: %{player: second, revealed: [card], to: :graveyard}
    }

    assert {text, 999} = Labels.option({:choose, 999}, d, s)
    assert text =~ "Lightning Bolt"
    assert [%Object{id: 999}] = Labels.revealed(d)
  end

  test "additional costs a spell is cast for" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)

    label = fn name, i ->
      spell = %Object{id: 900, card: Card.get(name), owner: 0, controller: 0}
      d = %Doppelgang.Decision{player: 0, kind: :additional_cost, context: %{spell: 900}}
      assert Labels.prompt(d, %{s | stack: [spell]}) =~ name
      {:additional, i} |> Labels.option(d, %{s | stack: [spell]}) |> elem(0)
    end

    assert label.("Voltage Surge", 0) == "Sacrifice an artifact"
    assert label.("Voltage Surge", 1) == "Without the additional cost"
    assert label.("Disruption Protocol", 0) == "Tap an artifact"
    assert label.("Disruption Protocol", 1) == "Pay {1}"
    assert label.("March of Swirling Mist", 0) == "Pay the full cost"
    assert label.("March of Swirling Mist", 2) == "Exile 2 from your hand: costs {4} less"
    assert label.("Explosive Singularity", 3) == "Tap 3: costs {3} less"
  end

  test "counters shared out, no mode, and a card exiled face down read as such" do
    s = Doppelgang.new(List.duplicate(List.duplicate("Plains", 40), 2))

    share = %Doppelgang.Decision{
      player: 0,
      kind: :choose_each,
      context: %{
        left: 3,
        chosen: [],
        requirement: :creature,
        actions: [{:put_counters, :p1p1, 1, :each}]
      }
    }

    assert Labels.prompt(share, s) =~ "3 left"

    modes = %Doppelgang.Decision{player: 0, kind: :choose_modes, context: %{ability: 1}}
    assert {"No mode", nil} = Labels.option({:modes, []}, modes, s)

    dig = %Doppelgang.Decision{
      player: 0,
      kind: :dig,
      context: %{cards: [], into: {:exile, %{hatching: 1}}, owner: 0}
    }

    assert Labels.prompt(dig, s) =~ "face down"
  end

  test "an optional action says what it is" do
    state = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)])

    for {action, words} <- [
          {{:discard_one, :any}, "Discard a card?"},
          {{:search_land, %{types: :any, basic: true}, :hand}, "Search your library?"},
          {{:choose_from_hand, 0, :nonland, :discard}, "Choose a card for them to discard?"}
        ] do
      d = %Doppelgang.Decision{
        player: 0,
        kind: :may,
        options: [:yes, :no],
        context: %{source: 0, action: [action]}
      }

      assert Labels.prompt(d, state) =~ words
    end
  end

  test "what may be done, how many times, and modes say what they are" do
    s = Doppelgang.new(List.duplicate(List.duplicate("Plains", 40), 2))
    may = &Labels.prompt(%Doppelgang.Decision{player: 0, kind: :may, context: &1}, s)
    assert may.(%{action: [{:discard, 1, :you}], source: nil}) == "Discard a card?"
    assert may.(%{action: [{:pay_mana, [1, :U]}], source: nil}) == "Pay {1}{U}?"

    times = %Doppelgang.Decision{player: 0, kind: :pay_times, context: %{cost: [1, :U]}}
    assert Labels.prompt(times, s) == "Pay {1}{U} how many times?"
    assert Labels.option({:times, 3}, times, s) == {"Pay {3}{U}{U}{U}", nil}

    spell = %Object{id: 900, card: Card.get("Season of Renewal"), owner: 0, controller: 0}
    s = %{s | stack: [spell]}
    modes = %Doppelgang.Decision{player: 0, kind: :choose_modes, context: %{spell: 900}}

    assert {"Return target enchantment card from your graveyard to your hand.", nil} =
             Labels.option({:modes, [1]}, modes, s)

    # The back of a card has no text of its own to quote.
    ability = %{modes: [%{}, %{}]}

    orochi = %Object{
      id: 901,
      card: Card.get_any("Kirin-Touched Orochi"),
      owner: 0,
      controller: 0,
      ability: ability
    }

    modes = %{modes | context: %{ability: 901}}
    assert Labels.option({:modes, [1]}, modes, %{s | stack: [orochi]}) == {"Mode 2", nil}
  end

  test "what an effect asks to do says what it is" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    {tech, s} = put(s, 0, "Covert Technician")

    asked = fn action ->
      context = %{action: action, source: tech}
      Labels.prompt(%Doppelgang.Decision{player: 0, kind: :may, context: context}, s)
    end

    assert asked.([{:discard_one, :artifact}]) =~ "Discard an artifact card"

    assert asked.([{:put_from_hand, :artifact, 2, false}]) =~
             "Put an artifact card from your hand"

    assert asked.([{:draw, 1, :you}]) =~ "Draw a card"
  end

  test "the log says what is targeted, whose it is, and which counters it got" do
    s = Doppelgang.new([List.duplicate("Plains", 60), List.duplicate("Plains", 60)], seed: 1)
    {court, s} = put(s, 0, "Court of Garenbrig")
    {mine, s} = put(s, 0, "Ornithopter")
    {theirs, s} = put(s, 1, "Ornithopter")

    s =
      Enum.reduce(
        [
          {:enters, 1, "Grizzly Bears", 900},
          {:trigger, 0, "Court of Garenbrig", 901},
          {:target, 0, 901, {:permanent, mine}},
          {:target, 0, 901, {:permanent, theirs}},
          {:counters, mine, :p1p1, 2, 0},
          {:remove_counters, court, :stun, 1},
          {:activate, 1, "Walking Ballista", 902},
          {:target, 1, 902, {:player, 0}},
          {:target, 1, 902, {:permanent, 900}}
        ],
        %{s | events: []},
        &State.event(&2, &1)
      )

    assert s |> Labels.events() |> Enum.reverse() |> Enum.map(&elem(&1, 0)) == [
             "Grizzly Bears entered under the bot's control",
             "Court of Garenbrig triggered",
             "Court of Garenbrig targets your Ornithopter",
             "Court of Garenbrig targets the bot's Ornithopter",
             "Your Ornithopter got 2 +1/+1 counters",
             "Your Court of Garenbrig lost a stun counter",
             "Bot activated Walking Ballista",
             "Walking Ballista targets you",
             "Walking Ballista targets the bot's Grizzly Bears"
           ]
  end
end
