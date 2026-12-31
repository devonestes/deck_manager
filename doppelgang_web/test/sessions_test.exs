defmodule DoppelgangWeb.SessionsTest do
  # Not async: tests point the recorder and the flags at their own folders (environment variables).
  use ExUnit.Case, async: false

  alias Doppelgang.Deckbuilder
  alias DoppelgangWeb.{DraftSession, GameSession, Labels}

  # These tests check the table (pauses, wording, flags), not the bot's strength: a bot
  # without the replays the table's own uses, so games stay quick.
  @cheap [replay_attacks: false, replay_blocks: false, replay_plays: false, replays: 1]

  # Games go on through the table's pauses after the bot's moves.
  defp new_game(mine, theirs, name, seed),
    do: mine |> GameSession.new(theirs, name, seed, @cheap) |> ready()

  defp act(g, i), do: g |> GameSession.act(i) |> ready()
  defp ready(%{paused: true} = g), do: g |> GameSession.continue() |> ready()
  defp ready(g), do: g

  defp draft(seed) do
    Enum.reduce(1..45, DraftSession.new(seed), fn _, d ->
      refute DraftSession.done?(d)
      DraftSession.take(d, 0)
    end)
  end

  test "a draft gives every seat 45 picks" do
    d = draft(1)
    assert DraftSession.done?(d)
    assert length(DraftSession.picks(d)) == 45
    assert Enum.all?(d.pools, fn {_, pool} -> length(pool) == 45 end)
  end

  # A draft of `env` to its end, the first card taken every time.
  defp draft(seed, env) do
    Enum.reduce_while(1..60, DraftSession.new(seed, env), fn _, d ->
      if DraftSession.done?(d), do: {:halt, d}, else: {:cont, DraftSession.take(d, 0)}
    end)
  end

  test "the new cubes and sets are drafted, and a game of one plays with every option labelled" do
    drafts =
      for env <-
            [:peasant, :temur, :fra, :fin, :peasant_december, :vintage_august] ++
              [:final_fantasy_remastered, :duskmourn_remastered],
          into: %{} do
        d = draft(2, env)
        assert DraftSession.done?(d)
        packs = if Doppelgang.Environment.kind(env) == :set, do: 14, else: 15
        assert length(DraftSession.picks(d)) == 3 * packs
        assert Enum.all?(d.pools, fn {_, pool} -> length(pool) == 3 * packs end)
        {env, d}
      end

    d = drafts.fra
    mine = d |> DraftSession.picks() |> Deckbuilder.build(d.values) |> Deckbuilder.decklist()
    [{_, bot} | _] = DraftSession.bot_decks(d)
    game = new_game(mine, Deckbuilder.decklist(bot), "bot", 2)

    # A short game: the first choices, enough to cast spells and attack.
    Enum.reduce_while(1..150, {game, :rand.seed_s(:exsss, 2)}, fn _, {g, rng} ->
      case GameSession.decision(g) do
        nil ->
          {:halt, {g, rng}}

        decision ->
          for o <- decision.options do
            assert {text, _} = Labels.option(o, decision, g.state)
            refute text =~ ~r/card \d+|\{:/, "#{inspect(o)} reads #{text}"
          end

          assert is_binary(Labels.prompt(decision, g.state))
          {i, rng} = :rand.uniform_s(length(decision.options), rng)
          {:cont, {act(g, i - 1), rng}}
      end
    end)
  end

  test "a whole game against the bot plays through with any choices, every option labelled" do
    for seed <- [1] do
      d = draft(seed)
      mine = d |> DraftSession.picks() |> Deckbuilder.build(d.values) |> Deckbuilder.decklist()
      [{_, bot} | _] = DraftSession.bot_decks(d)
      game = new_game(mine, Deckbuilder.decklist(bot), "bot", seed)
      rng = :rand.seed_s(:exsss, seed)

      game =
        Enum.reduce_while(1..3000, {game, rng}, fn _, {g, rng} ->
          case GameSession.decision(g) do
            nil ->
              {:halt, {g, rng}}

            decision ->
              for o <- decision.options do
                assert {text, _} = Labels.option(o, decision, g.state)
                assert is_binary(text)
                refute text =~ ~r/card \d+/, "#{inspect(o)} reads #{text}"
              end

              assert is_binary(Labels.prompt(decision, g.state))
              {i, rng} = :rand.uniform_s(length(decision.options), rng)
              {:cont, {act(g, i - 1), rng}}
          end
        end)
        |> elem(0)

      assert GameSession.result(game), "game #{seed} didn't finish"
      assert Labels.events(game.state) != []
    end
  end

  test "the bot's moves pause the game for the player to see, and skipping plays them all" do
    g = GameSession.new(Doppelgang.Decks.get("WG"), Doppelgang.Decks.get("UR"), "bot", 3, @cheap)

    pauses =
      Enum.reduce_while(1..300, {g, 0}, fn _, {g, pauses} ->
        cond do
          pauses > 5 or GameSession.result(g) ->
            {:halt, pauses}

          g.paused ->
            # Paused only while it's the bot's to play on: never with a choice of the player's.
            refute match?(%{player: 0}, GameSession.decision(g)) and
                     length(GameSession.decision(g).options) > 1

            {:cont, {GameSession.continue(g), pauses + 1}}

          true ->
            {:cont, {GameSession.act(g, 0), pauses}}
        end
      end)

    assert pauses > 5

    # Skipping ahead plays on to the player's next decision without stopping.
    g = GameSession.new(Doppelgang.Decks.get("WG"), Doppelgang.Decks.get("UR"), "bot", 3, @cheap)

    g =
      Enum.reduce_while(1..200, g, fn _, g ->
        if g.paused, do: {:halt, g}, else: {:cont, GameSession.act(g, 0)}
      end)

    assert g.paused
    refute GameSession.finish_moves(g).paused
  end

  @tag :tmp_dir
  test "the bot's moves are worded, and a flagged one replays", %{tmp_dir: dir} do
    before = System.get_env("FLAGS_DIR")
    System.put_env("FLAGS_DIR", dir)

    on_exit(fn ->
      if before, do: System.put_env("FLAGS_DIR", before), else: System.delete_env("FLAGS_DIR")
    end)

    moves =
      Enum.flat_map(1..1, fn seed ->
        g = new_game(Doppelgang.Decks.get("WG"), Doppelgang.Decks.get("UR"), "bot", seed)

        g =
          Enum.reduce_while(1..150, g, fn _, g ->
            case GameSession.decision(g) do
              nil ->
                {:halt, g}

              d ->
                {:cont,
                 act(
                   g,
                   rem(:erlang.phash2({seed, g.state.moment}), length(d.options))
                 )}
            end
          end)

        for m <- GameSession.bot_moves(g), do: {g, m}
      end)

    assert moves != []

    for {_, m} <- moves do
      text = DoppelgangWeb.Labels.bot_move(m)
      assert is_binary(text) and text != ""
      refute text =~ ~r/card \d+/, text
    end

    {g, m} =
      Enum.find(moves, fn {_, m} -> hd(m.entries).decision.kind == :attack end) || hd(moves)

    path = DoppelgangWeb.Flags.save(g, m, "test")
    assert File.exists?(path)
    assert [{_, flag}] = DoppelgangWeb.Flags.all()
    assert flag.note == "test"
    # The same code in the same position gives the same answer.
    assert DoppelgangWeb.Flags.replay(flag) == flag.did
  end

  test "damage assigned to a player is worded" do
    g = new_game(Doppelgang.Decks.get("WG"), Doppelgang.Decks.get("UR"), "bot", 1)
    [creature | _] = g.state.players[0].library
    option = {:assign, [{creature.id, 2}, {{:player, 1}, 3}]}
    d = %Doppelgang.Decision{player: 0, kind: :assign_damage, options: [option], context: %{}}
    assert {"Assign 2 to " <> rest, nil} = Labels.option(option, d, g.state)
    assert rest =~ "3 to the bot"
  end

  @tag :tmp_dir
  test "resigning ends the game at once, also in the middle of the bot's moves", %{tmp_dir: dir} do
    before = System.get_env("RECORD_DIR")
    System.put_env("RECORD_DIR", dir)
    on_exit(fn -> System.put_env("RECORD_DIR", before) end)

    start =
      GameSession.new(Doppelgang.Decks.get("WG"), Doppelgang.Decks.get("UR"), "bot", 3, @cheap)

    paused =
      Enum.reduce_while(1..300, start, fn _, g ->
        if g.paused, do: {:halt, g}, else: {:cont, GameSession.act(g, 0)}
      end)

    assert paused.paused

    for {g, i} <- Enum.with_index([start, paused]) do
      g = GameSession.resign(%{g | record_id: "game#{i}"})
      assert %{winner: 1, losers: %{0 => :resigned}} = GameSession.result(g)
      assert GameSession.decision(g) == nil and not g.paused
      assert GameSession.continue(g) == g and GameSession.resign(g) == g
      assert Enum.any?(Labels.events(g.state), &(inspect(&1) =~ "Resigned"))
      saved = [dir, "game#{i}", "result.etf"] |> Path.join() |> File.read!()
      assert %{winner: 1, resigned: true} = :erlang.binary_to_term(saved)
    end
  end

  @tag :tmp_dir
  test "a finished game is recorded for training", %{tmp_dir: dir} do
    before = System.get_env("RECORD_DIR")
    System.put_env("RECORD_DIR", dir)
    on_exit(fn -> System.put_env("RECORD_DIR", before) end)

    g = new_game(Doppelgang.Decks.get("WG"), Doppelgang.Decks.get("UR"), "bot", 5)

    g =
      Enum.reduce_while(1..3000, g, fn _, g ->
        case GameSession.decision(g) do
          nil -> {:halt, g}
          d -> {:cont, act(g, rem(:erlang.phash2(g.state.moment), length(d.options)))}
        end
      end)

    assert GameSession.result(g)
    [folder] = File.ls!(dir)
    files = File.ls!(Path.join(dir, folder))
    assert "result.etf" in files
    assert length(files) > 3
    result = Path.join([dir, folder, "result.etf"]) |> File.read!() |> :erlang.binary_to_term()
    assert result.winner == GameSession.result(g).winner
  end
end
