Code.require_file("support.exs", __DIR__)

defmodule Doppelgang.Entity.EncodeTest do
  use ExUnit.Case, async: false

  alias Doppelgang.{Card, Object, State}
  alias Doppelgang.Entity.Encode
  alias Doppelgang.EntityCase, as: C

  @zones [:battlefield, :hand, :stack, :graveyard, :exile, :choice, :library, :hidden]

  setup_all do
    snaps = C.snapshots(1, 700) ++ C.snapshots(2, 700)
    {:ok, snaps: snaps}
  end

  defp floats(bin), do: for(<<x::float-32-native <- bin>>, do: x)

  defp rows(pos) do
    pos.entities |> floats() |> Enum.chunk_every(Encode.entity_size())
  end

  defp dynamic(row), do: Enum.drop(row, Encode.static_size())

  defp zone_of(row) do
    flags = row |> dynamic() |> Enum.take(length(@zones))
    assert Enum.sum(flags) == 1.0
    Enum.at(@zones, Enum.find_index(flags, &(&1 == 1.0)))
  end

  # Offsets inside the dynamic part, after the 8 zone flags.
  @controller 8
  @tapped 10
  @sick 11
  @damage 18
  @p1p1 23

  defp dyn(row, i), do: Enum.at(dynamic(row), i)

  defp id_row(pos, id) do
    i = Enum.find_index(pos.ids, &(&1 == id))
    {i, i && Enum.at(rows(pos), i)}
  end

  test "sizes of every part of a position", %{snaps: snaps} do
    assert length(snaps) > 100

    for %{view: view, decision: d, hint: hint} <- snaps do
      pos = Encode.position(view, d, hint)
      assert byte_size(pos.entities) == pos.n * Encode.entity_size() * 4
      assert byte_size(pos.global) == Encode.global_size() * 4
      assert byte_size(pos.extras) == pos.a * Encode.extras() * 4
      assert length(pos.types) == pos.a
      assert length(pos.refs) == pos.a
      assert pos.a == length(d.options)
      assert length(pos.ids) == pos.n
      assert Enum.all?(pos.refs, &(length(&1) == 3))
      assert pos.n <= elem(Encode.limits(), 0)
    end
  end

  @tag :slow
  test "hand, battlefield, graveyard and stack objects appear in their zones", %{snaps: snaps} do
    seen =
      for %{view: view, decision: d, hint: h} <- snaps, reduce: MapSet.new() do
        acc ->
          pos = Encode.position(view, d, h)
          me = view.player
          opp = Enum.find(view.order, &(&1 != me))

          for o <- view.hand do
            {i, row} = id_row(pos, o.id)
            assert i != nil, "hand card missing"
            assert zone_of(row) == :hand
            assert dyn(row, @controller) == 1.0
          end

          bf = Enum.filter(view.battlefield, &(&1.id in pos.ids))

          for o <- bf do
            {_, row} = id_row(pos, o.id)
            assert zone_of(row) == :battlefield
            assert dyn(row, @controller) == if(o.controller == me, do: 1.0, else: 0.0)
          end

          for o <- view.stack do
            {_, row} = id_row(pos, o.id)
            assert zone_of(row) == :stack
          end

          for o <-
                Enum.take(view.players[me].graveyard, 8) ++
                  Enum.take(view.players[opp].graveyard, 8) do
            {i, row} = id_row(pos, o.id)
            assert i != nil
            assert zone_of(row) == :graveyard
          end

          for o <- Enum.take(view.players[me].exile, 4) do
            {_, row} = id_row(pos, o.id)
            assert zone_of(row) == :exile
          end

          Enum.reduce(
            [
              {view.hand != [], :hand},
              {Enum.any?(view.battlefield, &(&1.controller == me)), :mine},
              {Enum.any?(view.battlefield, &(&1.controller == opp)), :theirs},
              {view.stack != [], :stack},
              {view.players[me].graveyard != [] or view.players[opp].graveyard != [], :gy},
              {view.players[me].exile != [], :exile}
            ],
            acc,
            fn
              {true, k}, a -> MapSet.put(a, k)
              _, a -> a
            end
          )
      end

    for k <- [:hand, :mine, :theirs, :gy] do
      assert k in seen, "never reached #{k}"
    end

    # A spell on the stack and exile are not guaranteed in a short game.
    if :stack not in seen, do: IO.puts("  (no stack position reached)")
    if :exile not in seen, do: IO.puts("  (no exile position reached)")
  end

  test "a choice's objects are rows in the choice zone" do
    snaps = C.snapshots(1, 40)
    %{view: view, decision: d} = Enum.find(snaps, &(&1.view.hand != []))
    found = Enum.take(view.hand, 2)

    decision = %{
      d
      | kind: :search,
        options: [{:search, hd(found).id}, :fail_to_find],
        context: %{found: found}
    }

    pos = Encode.position(view, decision, nil)
    # Hand cards are also shown as hand rows; a choice row follows them.
    choice = for {id, row} <- Enum.zip(pos.ids, rows(pos)), zone_of(row) == :choice, do: id
    assert choice == Enum.map(found, & &1.id)
    assert pos.refs |> hd() |> hd() > 0
  end

  test "tapped, summoning sick, counters and damage show in a permanent's row", %{snaps: snaps} do
    %{view: view, decision: d, hint: h} =
      Enum.find(snaps, fn %{view: v} ->
        Enum.any?(v.battlefield, &(&1.controller == v.player and creature?(&1)))
      end)

    me = view.player
    target = Enum.find(view.battlefield, &(&1.controller == me and creature?(&1)))

    plain = %{target | tapped: false, summoning_sick: false, counters: %{}, damage: 0}
    {_, base} = id_row(position_with(view, d, h, plain), target.id)
    assert dyn(base, @tapped) == 0.0
    assert dyn(base, @sick) == 0.0
    assert dyn(base, @damage) == 0.0
    assert dyn(base, @p1p1) == 0.0

    changed = %{plain | tapped: true, summoning_sick: true, counters: %{p1p1: 2}, damage: 1}
    {_, row} = id_row(position_with(view, d, h, changed), target.id)
    assert dyn(row, @tapped) == 1.0
    assert dyn(row, @sick) == 1.0
    assert dyn(row, @damage) > 0.0
    assert dyn(row, @p1p1) == 0.5
    # Static features do not move.
    assert Enum.take(row, Encode.static_size()) == Enum.take(base, Encode.static_size())
  end

  defp creature?(o), do: :creature in o.card.types

  defp position_with(view, d, h, %Object{id: id} = o) do
    view = %{view | battlefield: Enum.map(view.battlefield, &if(&1.id == id, do: o, else: &1))}
    Encode.position(view, d, h)
  end

  test "swapping the opponent's hand and library changes nothing the player is shown", %{
    snaps: snaps
  } do
    swapped =
      Enum.filter(snaps, fn s -> length(s.state.players[opp(s)].hand) >= 2 end)
      |> Enum.take_every(7)

    assert length(swapped) > 10
    other = Card.get("Swamp")
    other2 = Card.get("Forest")

    for %{state: state, view: view, decision: d, hint: h} = s <- swapped do
      me = view.player
      opp = opp(s)
      p = State.player(state, opp)
      k = length(p.hand)

      # (1) hand and library trade places, (2) every hidden card becomes a land.
      {lib_head, lib_rest} = Enum.split(p.library, k)
      hand2 = lib_head
      lib2 = p.hand ++ lib_rest
      state2 = State.update_player(state, opp, &%{&1 | hand: hand2, library: lib2})

      state3 =
        State.update_player(state, opp, fn pl ->
          %{
            pl
            | hand: Enum.map(pl.hand, &%{&1 | card: other}),
              library: Enum.map(pl.library, &%{&1 | card: other2})
          }
        end)

      base = Encode.position(view, d, h)

      for st <- [state2, state3] do
        v2 = Doppelgang.view(st, me)
        assert v2.players[opp].hand == k
        assert Encode.position(v2, d, h) == base
      end

      assert base.opp_hand == k

      hidden = MapSet.new(Enum.map(p.hand ++ p.library, & &1.id))
      assert MapSet.disjoint?(hidden, MapSet.new(base.ids))

      mine = State.player(state, me)
      own_lib = MapSet.new(Enum.map(mine.library, & &1.id))
      # A surveil, scry or search shows its player the cards it is about.
      shown = for {k, cards} <- d.context || %{}, k in [:cards, :found], o <- cards, do: o.id
      allowed = MapSet.new(Enum.map(view.library_top, & &1.id) ++ shown)
      leaked = MapSet.difference(MapSet.intersection(own_lib, MapSet.new(base.ids)), allowed)
      assert MapSet.size(leaked) == 0
    end
  end

  defp opp(%{view: view}), do: Enum.find(view.order, &(&1 != view.player))

  test "the global row carries only the opponent's hand size", %{snaps: snaps} do
    s = Enum.find(snaps, fn s -> length(s.state.players[opp(s)].hand) >= 3 end)
    pos = Encode.position(s.view, s.decision, s.hint)
    g = floats(pos.global)
    assert Enum.at(g, 3) == min(s.view.players[opp(s)].hand / 7, 2.0)
  end

  test "static features: deterministic, name free, right width and finite", %{snaps: snaps} do
    card = Card.get("Swamp")
    clone = %{card | name: "Not A Swamp"}
    a = Encode.static(card)
    assert length(a) == Encode.static_size()
    assert Encode.static(card) == a
    assert Encode.static(clone) == a

    other = Card.get("Forest")
    refute Encode.static(other) == a

    for %{view: view, decision: d, hint: h} <- snaps do
      pos = Encode.position(view, d, h)

      for x <- floats(pos.entities) ++ floats(pos.global) ++ floats(pos.extras) do
        assert is_float(x)
        assert x == x, "NaN"
        assert abs(x) < 1.0e6
      end

      for o <- view.hand, do: assert(length(Encode.static(o.card)) == Encode.static_size())
    end
  end
end
