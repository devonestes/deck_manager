defmodule Mix.Tasks.Mtg.Play.Record do
  @shortdoc "Record games decision by decision for the game viewer"
  @moduledoc """
  Plays real 17Lands decks (a calibration set's `decks.jsonl`) through the
  game runner with every decision of both seats handed to the runner, and
  keeps the full board, the options and the choice at each one. Writes what
  the game viewer (`viewer/`) loads:

      data/play/viewer/games/<id>.json    one game: players, result, steps
      data/play/viewer/games/index.json   every recorded game
      data/play/viewer/cards.json         text of every card seen
      data/play/viewer/img/<name>.jpg     card images (Scryfall), downloaded once

  Then flags the decisions worth reviewing (`ml/play/review_flags.py`): the
  viewer shows only those by default.

      mix mtg.play.record BLB --games 4 [--policy forge] [--policy-b forge] [--seed 1]

  `--policy` is the policy set for the first seat (and the second, unless
  `--policy-b` is given): see `DeckManager.Play.policies/1`.
  """
  use Mix.Task

  alias DeckManager.Play
  alias DeckManager.Play.{Bridge, Game}
  alias DeckManager.Sim.Calibration

  @dir "data/play/viewer"
  @switches [games: :integer, policy: :string, policy_b: :string, seed: :integer]

  @impl true
  def run(args) do
    case OptionParser.parse(args, strict: @switches) do
      {opts, [set], []} ->
        Mix.Task.run("app.start")
        File.mkdir_p!(Path.join(@dir, "games"))
        File.mkdir_p!(Path.join(@dir, "img"))
        pol_a = Keyword.get(opts, :policy, "forge")
        pol_b = Keyword.get(opts, :policy_b, pol_a)
        seed0 = Keyword.get(opts, :seed, 1)
        {decks, _} = Calibration.decks(set, 0)
        {:ok, bridge} = Bridge.start_link()

        try do
          decks
          |> Enum.drop(2 * (seed0 - 1))
          |> Enum.chunk_every(2)
          |> Enum.take(Keyword.get(opts, :games, 4))
          |> Enum.with_index(seed0)
          |> Enum.each(fn {[{ia, a}, {ib, b}], seed} ->
            record(
              bridge,
              set,
              seed,
              {"d#{ia}", Play.cards(a)},
              {"d#{ib}", Play.cards(b)},
              pol_a,
              pol_b
            )
          end)
        after
          Bridge.stop(bridge)
        end

        index()
        cards()
        flag()

      _ ->
        Mix.raise(
          "usage: mix mtg.play.record <SET> [--games N] [--policy NAME] [--policy-b NAME] [--seed N]"
        )
    end
  end

  # Marks the decisions worth a human look (ml/play/review_flags.py); the viewer shows only those by default.
  defp flag do
    {out, status} =
      System.cmd("uv", ~w(run --project ml python ml/play/review_flags.py),
        stderr_to_stdout: true
      )

    Mix.shell().info(out)
    if status != 0, do: Mix.shell().error("flagging failed (exit #{status})")
  end

  defp record(bridge, set, seed, {na, ca} = a, {nb, cb} = b, pol_a, pol_b) do
    game =
      Game.play(bridge, a, b,
        seed: seed,
        record: true,
        policies: [Play.policies(pol_a), Play.policies(pol_b)]
      )

    id = "#{set}-#{seed}-#{na}-#{nb}"

    doc = %{
      id: id,
      set: set,
      seed: seed,
      players: [
        %{seat: "p0", deck: na, policies: pol_a, decklist: ca},
        %{seat: "p1", deck: nb, policies: pol_b, decklist: cb}
      ],
      winner: game.winner,
      turns: game.turns,
      reason: game.reason,
      steps: game.log
    }

    File.write!(Path.join([@dir, "games", "#{id}.json"]), Jason.encode!(doc))

    Mix.shell().info(
      "#{id}: #{na} vs #{nb}, winner #{game.winner || "none"} in #{game.turns} turns, " <>
        "#{length(game.log)} decisions (#{Enum.count(game.log, &(!&1[:trivial]))} with a choice)"
    )
  end

  defp index do
    games =
      Path.wildcard(Path.join([@dir, "games", "*.json"]))
      |> Enum.reject(&String.ends_with?(&1, "index.json"))
      |> Enum.map(fn path ->
        g = path |> File.read!() |> Jason.decode!()

        %{
          id: g["id"],
          file: "games/#{Path.basename(path)}",
          players: Enum.map(g["players"], &Map.take(&1, ["seat", "deck", "policies"])),
          winner: g["winner"],
          turns: g["turns"],
          steps: length(g["steps"])
        }
      end)

    File.write!(Path.join([@dir, "games", "index.json"]), Jason.encode!(games))
  end

  # Text for every card name seen in any recorded game, and its image when Scryfall has one.
  defp cards do
    names =
      Path.wildcard(Path.join([@dir, "games", "*.json"]))
      |> Enum.reject(&String.ends_with?(&1, "index.json"))
      |> Enum.flat_map(fn path ->
        g = path |> File.read!() |> Jason.decode!()
        decks = Enum.flat_map(g["players"], &Map.keys(&1["decklist"]))

        seen =
          for s <- g["steps"],
              s["board"],
              p <- s["board"]["players"],
              z <- ~w(hand battlefield graveyard exile),
              c <- p[z] || [],
              do: c["name"]

        decks ++ seen
      end)
      |> MapSet.new()

    raw =
      "data/scryfall/oracle_cards.json"
      |> File.read!()
      |> Jason.decode!()
      |> Enum.reduce(%{}, fn c, acc ->
        acc
        |> Map.put_new(c["name"], c)
        |> then(
          &case c["card_faces"] do
            [f | _] -> Map.put_new(&1, f["name"], c)
            _ -> &1
          end
        )
      end)

    cards =
      Map.new(names, fn name ->
        c = raw[name]
        face = (c && List.first(c["card_faces"] || [])) || c || %{}

        info =
          if c,
            do: %{
              cost: c["mana_cost"] || face["mana_cost"],
              type: c["type_line"],
              text:
                c["oracle_text"] ||
                  Enum.map_join(c["card_faces"] || [], "\n//\n", & &1["oracle_text"]),
              power: c["power"] || face["power"],
              toughness: c["toughness"] || face["toughness"],
              colors: c["colors"] || face["colors"]
            },
            else: %{}

        url = c && (c["image_uris"] || face["image_uris"] || %{})["normal"]
        {name, Map.put(info, :img, url && image(name, url))}
      end)

    File.write!(Path.join(@dir, "cards.json"), Jason.encode!(cards))

    Mix.shell().info(
      "#{map_size(cards)} cards, #{Enum.count(cards, fn {_, c} -> c.img end)} with images"
    )
  end

  defp image(name, url) do
    file =
      "img/" <>
        (name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> String.trim("-")) <>
        ".jpg"

    path = Path.join(@dir, file)

    if File.exists?(path) do
      file
    else
      # Scryfall asks for 50-100 ms between requests.
      Process.sleep(100)

      case Req.get(url, headers: [{"user-agent", "deck-manager-viewer/0.1"}], retry: :transient) do
        {:ok, %{status: 200, body: body}} ->
          File.write!(path, body)
          file

        _ ->
          nil
      end
    end
  end
end
