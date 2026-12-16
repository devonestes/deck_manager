defmodule DoppelgangWeb.SessionsTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Deckbuilder
  alias DoppelgangWeb.{DraftSession, GameSession, Labels}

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

  @tag timeout: 300_000
  test "whole games against the bot play through with any choices, every option labelled" do
    for seed <- 1..4 do
      d = draft(seed)
      mine = d |> DraftSession.picks() |> Deckbuilder.build(d.values) |> Deckbuilder.decklist()
      [{_, bot} | _] = DraftSession.bot_decks(d)
      game = GameSession.new(mine, Deckbuilder.decklist(bot), "bot", seed)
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
              {:cont, {GameSession.act(g, i - 1), rng}}
          end
        end)
        |> elem(0)

      assert GameSession.result(game), "game #{seed} didn't finish"
      assert Labels.events(game.state) != []
    end
  end
end
