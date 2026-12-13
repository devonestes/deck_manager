defmodule DeckManager.Play do
  @moduledoc """
  Our own game runner, with Forge underneath as the rules engine.

  Forge's `sim` mode plays whole games with its AI making every decision.
  Here the game loop is ours: `DeckManager.Play.Game` asks the deciding
  seat (`DeckManager.Play.Player`) for every decision, and each seat has a
  policy per kind of decision (`DeckManager.Play.Policy`). A policy can be
  Forge's AI, a learned model, or a rule, so the AI improves one decision
  kind at a time without touching Forge, and every game leaves a log of every
  decision at every priority pass.

      Play.round_robin([{"d1", deck1}, {"d2", deck2}], policies: %{"mulligan" => MyMulligan})

  `round_robin/2` returns games in `DeckManager.Sim.Forge.round_robin/2`'s
  shape, so the simulator and calibration can switch engines.
  """

  require Logger

  alias DeckManager.Play.{Bridge, Game}
  alias DeckManager.Sim.Cube

  @doc """
  Every deck plays every other (`[{name, deck}]`, where a deck is a built
  deck as `DeckManager.Sim.Forge.dck/2` takes it, or `%{card_name => count}`). Returns
  `{:ok, games}` with `%{a, b, winner, turns}` per game, plus `:seconds`,
  `:reason` and, with `log: true`, each game's decision `:log`.

  Options: `:match` (games per pairing, default 1), `:policies` (one map for
  every seat, or a function `fn a_name, b_name -> [policies_a, policies_b] end`), `:seed`, `:clock`,
  `:max_turns`, `:trace`, `:log` (keep the logs, default false), `:bridge`
  (reuse a running bridge instead of starting one).
  """
  def round_robin(decks, opts \\ []) do
    decks = Enum.map(decks, fn {name, deck} -> {name, cards(deck)} end)

    pairs =
      for {a, i} <- Enum.with_index(decks), {b, j} <- Enum.with_index(decks), i < j, do: {a, b}

    rounds = Keyword.get(opts, :match, 1)
    seed = Keyword.get(opts, :seed, :rand.uniform(1_000_000_000))

    with_bridge(opts, fn bridge ->
      games =
        for {{{na, _} = a, {nb, _} = b}, p} <- Enum.with_index(pairs), r <- 1..rounds do
          game =
            Game.play(bridge, a, b,
              policies: policies(opts[:policies], na, nb),
              seed: seed + 1000 * p + r,
              clock: Keyword.get(opts, :clock, 180),
              max_turns: Keyword.get(opts, :max_turns, 60),
              trace: Keyword.get(opts, :trace, :decisions),
              ai: opts[:ai],
              monte_carlo: opts[:monte_carlo]
            )

          if opts[:log], do: game, else: Map.drop(game, [:log])
        end

      {:ok, games}
    end)
  end

  @doc """
  Measure a policy set against Forge with paired games. For every pairing of
  `decks`, `:games` seeds (default 2) and both seats, the same game is played
  twice from the same seed: once with Forge deciding everything (`base`), once
  with `policies` for that seat (`test`). Games replay identically until a
  decision differs, so a changed result is down to the policy.

  Returns `{:ok, rows}`: `%{a, b, seed, seat, base, test, diverged}` with the
  winners' names, `seat` the deck playing the policy, and `diverged` the
  first logged decision where the two games differ (nil if they never do);
  `played: false` when probing showed the games identical (their winners are
  then unknown, and irrelevant: the result can't differ).
  Options: `:workers` (bridges in parallel, default 1), `:probe_turns` (play
  both games only this far first and skip the rest if they haven't diverged:
  for policies that only act early, like mulligans), `:seed`, `:clock`,
  `:max_turns`, `:ai`, `:monte_carlo`, `:on_row` (called with each row).
  """
  def paired(decks, policies, opts \\ []) do
    decks = Enum.map(decks, fn {name, deck} -> {name, cards(deck)} end)

    pairs =
      for {a, i} <- Enum.with_index(decks), {b, j} <- Enum.with_index(decks), i < j, do: {a, b}

    seed0 = Keyword.get(opts, :seed, 1)
    game_opts = Keyword.take(opts, [:clock, :max_turns, :ai, :monte_carlo, :probe_turns])
    on_row = Keyword.get(opts, :on_row, fn _ -> :ok end)

    jobs =
      for {{a, b}, p} <- Enum.with_index(pairs),
          g <- 1..Keyword.get(opts, :games, 2),
          seat <- [0, 1],
          do: {a, b, seed0 + 1000 * p + g, seat}

    workers = Keyword.get(opts, :workers, 1)

    rows =
      jobs
      |> Enum.with_index()
      |> Enum.group_by(fn {_, i} -> rem(i, workers) end, &elem(&1, 0))
      |> Map.values()
      |> Task.async_stream(
        fn chunk ->
          # A game that kills its JVM (a timeout or crash) is skipped and the bridge restarted,
          # rather than ending the whole run.
          Process.flag(:trap_exit, true)

          {rows, bridge} =
            Enum.reduce(chunk, {[], start_bridge()}, fn job, {rows, bridge} ->
              try do
                row = paired_game(bridge, job, policies, game_opts)
                on_row.(row)
                {[row | rows], bridge}
              catch
                :exit, reason ->
                  {{na, _}, {nb, _}, seed, _} = job

                  Logger.warning(
                    "paired game #{na} vs #{nb} seed #{seed} skipped: #{inspect(reason)}"
                  )

                  receive do
                    {:EXIT, ^bridge, _} -> :ok
                  after
                    1000 -> :ok
                  end

                  if Process.alive?(bridge), do: Bridge.stop(bridge)
                  {rows, start_bridge()}
              end
            end)

          if Process.alive?(bridge), do: Bridge.stop(bridge)
          Enum.reverse(rows)
        end,
        timeout: :infinity
      )
      |> Enum.flat_map(fn {:ok, rows} -> rows end)

    {:ok, rows}
  end

  defp start_bridge do
    {:ok, bridge} = Bridge.start_link()
    bridge
  end

  defp paired_game(bridge, {{na, _} = a, {nb, _} = b, seed, seat}, policies, game_opts) do
    pols = if seat == 0, do: [policies, %{}], else: [%{}, policies]
    {probe, game_opts} = Keyword.pop(game_opts, :probe_turns)

    play = fn p, extra ->
      Game.play(bridge, a, b, [seed: seed, policies: p] ++ extra ++ game_opts)
    end

    full = fn ->
      {base, test} = {play.([%{}, %{}], []), play.(pols, [])}
      {base, test, divergence(base, test)}
    end

    # With :probe_turns both games are first played only that far. If they haven't diverged by then
    # (the policy can't act later, as with mulligans), the full games would be identical: skip them.
    {base, test, diverged} =
      if probe do
        {pb, pt} = {play.([%{}, %{}], until_turn: probe), play.(pols, until_turn: probe)}

        if divergence(pb, pt) == nil,
          do: {%{pb | winner: :same}, %{pt | winner: :same}, nil},
          else: full.()
      else
        full.()
      end

    %{
      a: na,
      b: nb,
      seed: seed,
      seat: if(seat == 0, do: na, else: nb),
      played: base.winner != :same,
      base: base.winner,
      test: test.winner,
      base_turns: base.turns,
      test_turns: test.turns,
      diverged: diverged
    }
  end

  defp divergence(base, test) do
    key = fn e -> {e.player, e.kind, e.turn, e.phase, e.choice} end

    Enum.zip(base.log, test.log)
    |> Enum.find(fn {x, y} -> key.(x) != key.(y) end)
    |> case do
      nil -> if length(base.log) == length(test.log), do: nil, else: %{at: "end of log"}
      {x, y} -> %{turn: y.turn, kind: y.kind, player: y.player, forge: x.choice, policy: y.choice}
    end
  end

  defp policies(nil, _, _), do: [%{}, %{}]
  defp policies(f, a, b) when is_function(f, 2), do: f.(a, b)
  defp policies(%{} = p, _, _), do: [p, p]

  defp with_bridge(opts, f) do
    case opts[:bridge] do
      nil ->
        {:ok, bridge} = Bridge.start_link()

        try do
          f.(bridge)
        after
          if Process.alive?(bridge), do: Bridge.stop(bridge)
        end

      bridge ->
        f.(bridge)
    end
  end

  @kinds ~w(mulligan bottom priority pay_mana targets attack block damage_assignment trigger_order
            choose_cards choose_spell scry surveil mode x_value confirm)

  @doc "Every decision kind the bridge can hand off."
  def kinds, do: @kinds

  @doc """
  Named policy sets for runs: `"forge"` (Forge's AI decides everything),
  `"random"` (every handed-off kind answered at random: a fuzz test) and
  `"mulligan"` (the learned mulligan model, Forge for everything else).
  """
  def policies("forge"), do: %{}
  def policies("random"), do: Map.new(@kinds, &{&1, DeckManager.Play.Policy.Random})
  def policies("mulligan"), do: %{"mulligan" => DeckManager.Play.Policy.Mulligan}
  def policies(name), do: raise(ArgumentError, "unknown policy set #{inspect(name)}")

  @doc "A deck as `%{forge_card_name => count}`."
  def cards(%{spells: spells, lands: lands, basics: basics}) do
    (spells ++ lands)
    |> Enum.frequencies_by(&Cube.forge_name/1)
    |> Map.merge(Map.new(basics), fn _, a, b -> a + b end)
  end

  def cards(%{} = names), do: names
end
