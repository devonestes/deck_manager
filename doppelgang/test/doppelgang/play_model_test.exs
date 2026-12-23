defmodule Doppelgang.PlayModelTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Agents.Rules
  alias Doppelgang.{Card, Decks, Object, PlayModel, State}

  defp act!(s, action) do
    {:ok, s} = Doppelgang.act(s, action)
    s
  end

  defp choose(s, opts) do
    decision = Doppelgang.decision(s)
    view = Doppelgang.view(s, decision.player)
    {action, _} = Rules.choose(view, decision, Rules.init(decision.player, opts))
    action
  end

  defp started do
    s =
      Doppelgang.new([Decks.starter("WG"), Decks.starter("WG")], seed: 2, shuffle: false)
      |> act!(:play)
      |> act!(:keep)
      |> act!(:keep)

    {s, hd(s.order), List.last(s.order)}
  end

  defp put(s, p, name, attrs \\ []) do
    object =
      struct!(Object, [id: s.next_id, card: Card.get(name), owner: p, controller: p] ++ attrs)

    %{State.put_battlefield(s, s.battlefield ++ [object]) | next_id: s.next_id + 1}
  end

  defp pass_until(s, stop?) do
    decision = Doppelgang.decision(s)

    cond do
      stop?.(s) -> s
      decision.kind in [:attack, :block] -> pass_until(act!(s, :done), stop?)
      decision.kind == :discard -> pass_until(act!(s, hd(decision.options)), stop?)
      true -> pass_until(act!(s, :pass), stop?)
    end
  end

  defp at_attackers(s), do: pass_until(s, &(&1.turn == 3 and &1.step == :declare_attackers))

  defp ids(s, p, name),
    do: for(o <- s.battlefield, o.controller == p, o.card.name == name, do: o.id)

  describe "parameters change decisions" do
    # Two Bears against two tapped Lions at 3 life: the default keeps one at home.
    defp racing_position do
      {s, first, second} = started()
      s = s |> put(first, "Grizzly Bears") |> put(first, "Grizzly Bears") |> at_attackers()

      s
      |> put(second, "Savannah Lions", tapped: true)
      |> put(second, "Savannah Lions", tapped: true)
      |> State.update_player(first, &%{&1 | life: 3})
    end

    defp attackers_declared(s, opts) do
      case choose(s, opts) do
        :done -> length(Doppelgang.decision(s).context.declared)
        attack -> s |> act!(attack) |> attackers_declared(opts)
      end
    end

    test "home_margin lets it attack with more when it can afford to be hit" do
      s = racing_position()
      assert attackers_declared(s, []) == 1
      assert attackers_declared(s, home_margin: 4) == 2
    end

    test "block_slack makes it block when the block costs it a little" do
      {s, first, second} = started()
      s = s |> put(first, "Colossal Dreadmaw") |> put(second, "Grizzly Bears") |> at_attackers()
      [dreadmaw] = ids(s, first, "Colossal Dreadmaw")
      [bears] = ids(s, second, "Grizzly Bears")

      s = s |> act!({:attack, dreadmaw}) |> act!(:done) |> pass_until(&(&1.pending != nil))
      assert choose(s, []) == :done
      assert choose(s, block_slack: 5.0) == {:block, bears, dreadmaw}
    end

    test "defaults are unchanged" do
      config = Rules.init(0, [])
      assert config.race_margin == 0
      assert config.home_margin == 0
      assert config.block_slack == 0.0
      assert config.chump_reserve == 0
      assert config.trade_slack == -100.0
    end
  end

  describe "the model" do
    test "it saves and loads" do
      path = Path.join(System.tmp_dir!(), "play_model_#{System.unique_integer([:positive])}.etf")
      model = PlayModel.new("fdn", %{3 => %{params: [block_at: 20], value: nil}})
      assert PlayModel.save(model, path) == path
      assert PlayModel.load(path) == model
      File.rm!(path)
    end

    test "an agent reads its deck's archetype's parameters, under what it was given" do
      deck = fdn_deck()
      id = PlayModel.archetype("fdn", deck)
      assert is_integer(id)

      model = PlayModel.new("fdn", %{id => %{params: [block_at: 20, home_margin: 3], value: nil}})
      assert PlayModel.options(model, deck) == [block_at: 20, home_margin: 3]

      config = Rules.init(0, deck: deck, play_model: model)
      assert config.block_at == 20
      assert config.home_margin == 3

      config = Rules.init(0, deck: deck, play_model: model, block_at: 5)
      assert config.block_at == 5
      assert config.home_margin == 3
    end

    test "a deck of another archetype, or without a model, plays the defaults" do
      deck = fdn_deck()
      id = PlayModel.archetype("fdn", deck)
      model = PlayModel.new("fdn", %{(id + 1) => %{params: [block_at: 20], value: nil}})
      assert Rules.init(0, deck: deck, play_model: model).block_at == 12
      assert Rules.init(0, deck: deck).block_at == 12
      assert Rules.init(0, play_model: model).block_at == 12
    end

    @tag :slow
    test "the shipped model loads, with a value network for some archetypes" do
      model = PlayModel.load("fdn")
      assert model.set == "fdn"
      assert map_size(model.archetypes) == 20
      assert Enum.any?(model.archetypes, fn {_, a} -> a.value != nil end)
      assert Rules.init(0, deck: fdn_deck(), play_model: "fdn").block_at == 12
    end

    test "a value network is handed to the agent to judge with" do
      deck = fdn_deck()
      id = PlayModel.archetype("fdn", deck)
      value = Doppelgang.Value.load()
      model = PlayModel.new("fdn", %{id => %{params: [], value: value}})
      assert Rules.init(0, deck: deck, play_model: model).consider_model == value
    end
  end

  defp fdn_deck do
    spells = [
      {"Banishing Light", 1},
      {"Sun-Blessed Healer", 1},
      {"Spinner of Souls", 1},
      {"Skyknight Squire", 1},
      {"Leyline Axe", 1},
      {"Sylvan Scavenging", 1},
      {"Celestial Armor", 1},
      {"Scavenging Ooze", 1},
      {"Felling Blow", 1},
      {"Ajani's Pridemate", 1},
      {"Giant Growth", 1},
      {"Inspiring Paladin", 1},
      {"Overrun", 1},
      {"Apothecary Stomper", 1},
      {"Squad Rallier", 2},
      {"Beast-Kin Ranger", 1},
      {"Guarded Heir", 1},
      {"Vanguard Seraph", 1},
      {"Armasaur Guide", 1},
      {"Gnarlid Colony", 1},
      {"Cackling Prowler", 1},
      {"Wildwood Scourge", 1},
      {"Plains", 9},
      {"Forest", 8}
    ]

    Enum.flat_map(spells, fn {name, n} -> List.duplicate(name, n) end)
  end
end
