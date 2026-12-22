Code.require_file("support.exs", __DIR__)

defmodule Doppelgang.Entity.ActionTest do
  use ExUnit.Case, async: false

  alias Doppelgang.{Decision, Object}
  alias Doppelgang.Entity.{Encode, Net}
  alias Doppelgang.EntityCase, as: C

  setup_all do
    snaps = C.snapshots(1, 400)

    snap =
      Enum.find(snaps, fn s ->
        length(s.view.hand) >= 3 and
          length(Enum.filter(s.view.battlefield, &(&1.controller == s.view.player))) >= 2 and
          length(Enum.filter(s.view.battlefield, &(&1.controller != s.view.player))) >= 1
      end) || flunk("no suitable position reached")

    view = snap.view
    me = view.player
    [h1, h2, h3 | _] = view.hand
    [m1, m2 | _] = Enum.filter(view.battlefield, &(&1.controller == me))
    [t1 | _] = Enum.filter(view.battlefield, &(&1.controller != me))

    {:ok, view: view, me: me, h: [h1, h2, h3], m: [m1, m2], t1: t1}
  end

  defp floats(bin), do: for(<<x::float-32-native <- bin>>, do: x)

  defp extras(pos), do: pos.extras |> floats() |> Enum.chunk_every(Encode.extras())

  defp decision(view, kind, options, context \\ %{}),
    do: %Decision{player: view.player, kind: kind, options: options, context: context}

  defp index(pos, id), do: (Enum.find_index(pos.ids, &(&1 == id)) || -1) + 1

  defp check_net(pos) do
    assert Net.fits?(pos)
    t = Net.batch([pos])
    {b, n, f} = Nx.shape(t.ents)
    assert {b, f} == {1, Encode.entity_size()}
    assert n >= pos.n
    {1, a} = Nx.shape(t.types)
    assert a >= pos.a
    assert Nx.shape(t.refs) == {1, a, 3}
    assert Nx.shape(t.extras) == {1, a, Encode.extras()}
    assert Nx.shape(t.amask) == {1, a}
    assert Nx.shape(t.mask) == {1, n}
    assert Nx.to_number(Nx.sum(t.amask)) == pos.a
  end

  # Every kind of Doppelgang.Decision with plausible options.
  defp cases(%{h: [h1, h2, h3], m: [m1, m2], t1: t1}) do
    me_p = {:player, 0}
    foe_p = {:player, 1}
    bad = 9_999_999

    [
      {:play_or_draw, [:play, :draw], %{}},
      {:mulligan, [:keep, :mulligan], %{}},
      {:opening_hand, [{:begin, h1.id}, :decline], %{}},
      {:bottom, [{:bottom, h1.id}, {:bottom, h2.id}], %{}},
      {:priority,
       [
         :pass,
         {:play_land, h1.id},
         {:cast, h2.id},
         {:flashback, h3.id},
         {:cast_with, h1.id, :adventure},
         {:cast_with, h1.id, :omen},
         {:activate, m1.id, 0},
         {:activate_in_hand, h1.id, 0},
         {:activate_in_graveyard, h2.id, 1},
         {:play_land_back, h1.id},
         {:play_exiled_land, h1.id},
         {:play_library_land, h1.id},
         {:play_graveyard_land, h1.id}
       ], %{}},
      {:target,
       [
         {:target, me_p},
         {:target, foe_p},
         {:target, {:permanent, m1.id}},
         {:target, {:spell, h1.id}},
         :done
       ], %{spell: h1.id, requirement: :any}},
      {:order_triggers, [{:trigger_first, 0}, {:trigger_first, 1}], %{triggers: ["A", "B"]}},
      {:pay, [{:pay, :G}, {:pay, :R}, {:activate, m1.id, 0}], %{spell: h1.id, cost: %{}}},
      {:attack, [{:attack, m1.id}, {:attack, m2.id, t1.id}, :done], %{declared: []}},
      {:block, [{:block, m1.id, t1.id}, {:block, m2.id, t1.id}, :done], %{blocks: []}},
      {:assign_damage, [{:assign, [{m1.id, 2}, {m2.id, 1}]}, {:assign, [{m1.id, 3}]}],
       %{attacker: t1.id}},
      {:choose_from_hand, [{:choose, h1.id}, {:choose, h2.id}],
       %{player: 1, revealed: [h1, h2], to: :discard}},
      {:keep, [{:keep, m1.id}, {:keep, m2.id}], %{}},
      {:discard, [{:discard, h1.id}, {:discard, h2.id}], %{}},
      {:search, [{:search, h1.id}, {:search, h2.id}, :fail_to_find], %{found: [h1, h2]}},
      {:pay_unless, [:decline, {:pay, :U}, {:activate, m1.id, 0}], %{cost: %{}}},
      {:may, [:yes, :no], %{action: [], effects: [], source: 1}},
      {:pay_times, [{:times, 3}, {:times, 2}, {:times, 0}], %{cost: %{}}},
      {:choose_each, [{:choose, m1.id}, {:choose, m2.id}, :done],
       %{chosen: [], requirement: :any}},
      {:kicker, [:kick, :no_kick], %{}},
      {:buyback, [:buyback, :no_buyback], %{}},
      {:bargain, [:bargain, :no_bargain], %{}},
      {:replicate, [{:replicate, 2}, {:replicate, 1}, {:replicate, 0}], %{}},
      {:offspring, [{:offspring, 1}, {:offspring, 0}], %{}},
      {:squad, [{:squad, 2}, {:squad, 0}], %{}},
      {:choose_x, [{:x, 3}, {:x, 2}, {:x, 0}], %{}},
      {:divide, [{:divide, 1}, {:divide, 2}], %{spell: h1.id, target: me_p}},
      {:remove_counters_cost, [{:remove_counters, :p1p1}, {:remove_counters, :charge}],
       %{spell: h1.id, n: 1}},
      {:remove_counter_cost, [{:remove_counter, m1.id}, {:remove_counter, m2.id}], %{}},
      {:sacrifice, [{:sacrifice, m1.id}, {:sacrifice, m2.id}], %{spell: 1, requirement: :any}},
      {:tap_cost, [{:tap, m1.id}, {:tap, m2.id}], %{spell: 1, requirement: :any}},
      {:dig, [{:take, [h1.id, h2.id]}, {:take, [h1.id]}, {:take, []}], %{cards: [h1, h2]}},
      {:untap_lands, [{:untap, [m1.id, m2.id]}, {:untap, [m1.id]}],
       %{lands: [m1.id, m2.id], n: 1}},
      {:order_bottom, [{:bottom_order, [h1.id, h2.id]}, {:bottom_order, [h2.id, h1.id]}],
       %{cards: [h1.id, h2.id]}},
      {:order_top, [{:top_order, [h1.id, h2.id]}, {:top_order, [h2.id, h1.id]}],
       %{cards: [h1, h2]}},
      {:cast_among, [{:choose, h1.id}, :done], %{cards: [h1], pay: :free}},
      {:permanent_piles, [{:pile, m1.id}, {:pile, m2.id}, :done],
       %{player: 0, pile: [], left: [m1.id, m2.id]}},
      {:sacrifice_pile, [:first, :second], %{first: [m1.id], second: [m2.id]}},
      {:give_card, [{:give, h1.id}, {:give, h2.id}], %{player: 0, cards: [h1, h2]}},
      {:additional_cost, [{:additional, 0}, {:additional, 1}], %{}},
      {:choose_modes, [{:modes, [0, 2]}, {:modes, [1]}, {:modes, [0, 1, 2]}], %{spell: h1.id}},
      {:mutate, [:over, :under], %{spell: h1.id, permanent: m1.id}},
      {:top_or_bottom, [:top, :bottom], %{permanent: m1.id}},
      {:choose_quality, [{:choose, :creature}, {:colour, :R}, :artifacts], %{effect: :x}},
      {:return_to_hand, [{:choose, m1.id}, {:choose, m2.id}], %{source: 1}},
      {:colour, [{:colour, :W}, {:colour, :U}, {:colour, :B}], %{permanent: m1.id}},
      {:creature_type, [{:creature_type, "Elf"}, {:creature_type, "Goblin"}],
       %{permanent: m1.id}},
      {:land_type, [{:land_type, :island}, {:land_type, :swamp}], %{permanent: m1.id}},
      {:choose_host, [{:host, {:permanent, m1.id}}, {:host, {:player, 0}}, :no_host],
       %{permanent: m1.id}},
      {:splice, [{:splice, h1.id}, :no_splice], %{spell: 1}},
      {:dredge, [:draw, {:dredge, h1.id}], %{}},
      {:enter_as_copy, [{:copy, m1.id}, {:copy, t1.id}, :no_copy], %{permanent: m1.id}},
      {:pay_life_or_tap, [{:pay_life, 2}, :decline], %{permanent: m1.id}},
      {:separate_piles, [{:pile, [h1.id]}, {:pile, [h1.id, h2.id]}, {:pile, []}],
       %{cards: [h1, h2]}},
      {:choose_pile, [:face_up, :face_down], %{face_up: [h1], face_down_count: 1}},
      {:graveyard_take, [{:take, []}, {:take, [h1.id]}], %{cards: [h1]}},
      {:choose_kind, [{:choose, :creature}, {:choose, :land}], %{}},
      {:put_from_hand, [{:put, h1.id}, {:put, h2.id}], %{}},
      {:put_back, [{:put_back, h1.id}, {:put_back, h2.id}], %{}},
      {:tap_or_untap, [:tap, :untap], %{target: m1.id}},
      {:vote, [{:vote, h1.id}, {:vote, h2.id}], %{votes: %{}}},
      {:legend_rule, [{:keep, m1.id}, {:keep, m2.id}], %{permanents: [m1.id, m2.id]}},
      {:unknown_ids,
       [{:cast, bad}, {:attack, bad}, {:block, bad, bad}, {:target, {:permanent, bad}}], %{}}
    ]
  end

  test "every decision kind encodes with one option row per option", ctx do
    kinds = Enum.map(cases(ctx), &elem(&1, 0))
    assert length(kinds) == length(Enum.uniq(kinds))

    for {kind, options, context} <- cases(ctx) do
      d = decision(ctx.view, kind, options, context)

      for hint <- [nil, hd(options)] do
        pos = Encode.position(ctx.view, d, hint)
        assert pos.a == length(options), "#{kind}"
        assert length(pos.types) == pos.a
        assert length(pos.refs) == pos.a
        assert byte_size(pos.extras) == pos.a * Encode.extras() * 4
        assert Enum.all?(pos.types, &(&1 in 0..(Encode.type_buckets() - 1)))
        check_net(pos)
      end
    end
  end

  test "option types separate the common shapes", ctx do
    %{h: [h1, h2, _], m: [m1, m2]} = ctx
    t1 = ctx.t1

    options = [
      :pass,
      {:cast, h1.id},
      {:cast, h2.id},
      {:play_land, h1.id},
      {:attack, m1.id},
      {:attack, m2.id},
      {:block, m1.id, t1.id},
      {:activate, m1.id, 0},
      {:discard, h1.id},
      {:target, {:player, 0}},
      {:target, {:permanent, m1.id}},
      {:pay, :G},
      {:pay, :R},
      {:colour, :R},
      {:x, 3},
      :done,
      :yes,
      :no
    ]

    pos = Encode.position(ctx.view, decision(ctx.view, :priority, options), nil)
    t = pos.types
    at = fn o -> Enum.at(t, Enum.find_index(options, &(&1 == o))) end

    # The same tag on different ids is one type; different tags are different types.
    assert at.({:cast, h1.id}) == at.({:cast, h2.id})
    assert at.({:attack, m1.id}) == at.({:attack, m2.id})

    distinct = [
      :pass,
      {:cast, h1.id},
      {:play_land, h1.id},
      {:attack, m1.id},
      {:block, m1.id, t1.id},
      {:activate, m1.id, 0},
      {:discard, h1.id},
      {:target, {:player, 0}},
      {:target, {:permanent, m1.id}},
      {:pay, :G},
      {:pay, :R},
      {:colour, :R},
      {:x, 3},
      :done,
      :yes,
      :no
    ]

    types = Enum.map(distinct, at)
    assert length(Enum.uniq(types)) == length(types)
  end

  test "refs index the named entities, 1-based, and are 0 for unknown ids or none", ctx do
    %{h: [h1, h2, _], m: [m1, m2], t1: t1} = ctx

    options = [
      {:cast, h1.id},
      {:block, m1.id, t1.id},
      {:target, {:permanent, m2.id}},
      {:target, {:player, 1}},
      {:activate, m1.id, 0},
      {:assign, [{m1.id, 2}, {m2.id, 1}]},
      {:take, [h1.id, h2.id]},
      {:cast, 9_999_999},
      {:block, m1.id, 9_999_999},
      :pass,
      {:x, 3}
    ]

    pos = Encode.position(ctx.view, decision(ctx.view, :priority, options), nil)
    refs = Map.new(Enum.zip(options, pos.refs))

    for id <- [h1.id, h2.id, m1.id, m2.id, t1.id], do: assert(id in pos.ids)

    assert refs[{:cast, h1.id}] == [index(pos, h1.id), 0, 0]
    assert refs[{:block, m1.id, t1.id}] == [index(pos, m1.id), index(pos, t1.id), 0]
    assert refs[{:target, {:permanent, m2.id}}] == [index(pos, m2.id), 0, 0]
    assert refs[{:target, {:player, 1}}] == [0, 0, 0]
    assert refs[{:activate, m1.id, 0}] == [index(pos, m1.id), 0, 0]
    assert refs[{:assign, [{m1.id, 2}, {m2.id, 1}]}] == [index(pos, m1.id), index(pos, m2.id), 0]
    assert refs[{:take, [h1.id, h2.id]}] == [index(pos, h1.id), index(pos, h2.id), 0]
    assert refs[{:cast, 9_999_999}] == [0, 0, 0]
    assert refs[{:block, m1.id, 9_999_999}] == [index(pos, m1.id), 0, 0]
    assert refs[:pass] == [0, 0, 0]
    assert refs[{:x, 3}] == [0, 0, 0]

    for r <- pos.refs, i <- r, do: assert(i in 0..pos.n)
  end

  test "a block names both the blocker and the attacker", ctx do
    %{m: [m1, _], t1: t1} = ctx
    options = [{:block, m1.id, t1.id}]
    pos = Encode.position(ctx.view, decision(ctx.view, :block, options), nil)
    assert hd(pos.refs) == [index(pos, m1.id), index(pos, t1.id), 0]
  end

  test "the hint flag is set for the hinted option only", ctx do
    %{h: [h1, h2, _]} = ctx
    options = [:pass, {:cast, h1.id}, {:cast, h2.id}]
    d = decision(ctx.view, :priority, options)

    for {hint, i} <- Enum.with_index(options) do
      flags = d |> then(&Encode.position(ctx.view, &1, hint)) |> extras() |> Enum.map(&hd/1)
      assert flags == for(j <- 0..2, do: if(j == i, do: 1.0, else: 0.0))
    end

    flags = Encode.position(ctx.view, d, nil) |> extras() |> Enum.map(&hd/1)
    assert flags == [0.0, 0.0, 0.0]

    flags = Encode.position(ctx.view, d, {:cast, 9_999_999}) |> extras() |> Enum.map(&hd/1)
    assert flags == [0.0, 0.0, 0.0]
  end

  test "numbers, who and done land in the extras", ctx do
    %{h: [h1 | _], me: me} = ctx
    foe = 1 - me

    options = [
      {:x, 3},
      {:times, 2},
      {:modes, [0, 2]},
      {:assign, [{h1.id, 5}]},
      {:target, {:player, me}},
      {:target, {:player, foe}},
      :done,
      :pass
    ]

    ex =
      Encode.position(ctx.view, decision(ctx.view, :priority, options), nil)
      |> extras()
      |> then(&Map.new(Enum.zip(options, &1)))

    [_, n1, n2, _, who, done] = ex[{:x, 3}]
    assert_in_delta n1, 0.3, 1.0e-6
    assert {n2, who, done} == {0.0, 0.0, 0.0}
    assert_in_delta Enum.at(ex[{:times, 2}], 1), 0.2, 1.0e-6
    assert [_, a, b | _] = ex[{:modes, [0, 2]}]
    assert_in_delta a, 0.0, 1.0e-6
    assert_in_delta b, 0.2, 1.0e-6
    assert_in_delta Enum.at(ex[{:assign, [{h1.id, 5}]}], 1), 0.5, 1.0e-6
    assert Enum.at(ex[{:target, {:player, me}}], 4) == 1.0
    assert Enum.at(ex[{:target, {:player, foe}}], 4) == -1.0
    assert Enum.at(ex[:done], 5) == 1.0
    assert Enum.at(ex[:pass], 5) == 0.0
  end

  test "choice objects from a context are rows, and are not duplicated", ctx do
    %{h: [h1, h2, _]} = ctx
    d = decision(ctx.view, :dig, [{:take, [h1.id]}], %{cards: [h1, h2], other: :x})
    pos = Encode.position(ctx.view, d, nil)
    assert length(pos.ids) == length(Enum.uniq_by(Enum.zip(pos.ids, rows_zone(pos)), & &1))
    assert Enum.count(rows_zone(pos), &(&1 == :choice)) >= 1
    assert %Object{} = h1
  end

  defp rows_zone(pos) do
    zones = [:battlefield, :hand, :stack, :graveyard, :exile, :choice, :library, :hidden]

    for row <- pos.entities |> floats() |> Enum.chunk_every(Encode.entity_size()) do
      flags = row |> Enum.drop(Encode.static_size()) |> Enum.take(8)
      Enum.at(zones, Enum.find_index(flags, &(&1 == 1.0)))
    end
  end
end
