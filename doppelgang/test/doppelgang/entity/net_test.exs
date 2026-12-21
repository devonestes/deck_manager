Code.require_file("support.exs", __DIR__)

defmodule Doppelgang.Entity.NetTest.Checked do
  @moduledoc false
  @behaviour Doppelgang.Agent

  alias Doppelgang.Entity.Agent

  @impl true
  def init(player, opts), do: Agent.init(player, opts)

  @impl true
  def choose(view, decision, state) do
    {action, state} = Agent.choose(view, decision, state)

    unless action in decision.options,
      do: raise("illegal #{inspect(action)} among #{inspect(decision.options)}")

    send(self(), {:decided, action})
    {action, state}
  end
end

defmodule Doppelgang.Entity.NetTest do
  use ExUnit.Case, async: false

  alias Doppelgang.Entity.{Belief, Encode, Net, Server, Trainer}
  alias Doppelgang.EntityCase, as: C

  @moduletag timeout: 300_000

  setup_all do
    {:ok, _} = Application.ensure_all_started(:exla)
    params = Net.init(1)
    net = Net.new(params)
    snaps = C.snapshots(1, 500)

    positions =
      for %{view: v, decision: d, hint: h} <- snaps do
        Encode.position(v, d, h)
      end

    {:ok, params: params, net: net, positions: Enum.take_every(positions, 3) |> Enum.take(40)}
  end

  defp finite?(x), do: Nx.to_number(Nx.sum(Nx.add(Nx.is_nan(x), Nx.is_infinity(x)))) == 0

  test "predict gives a win probability and a distribution over each position's options", ctx do
    preds = Net.predict(ctx.net, ctx.positions)
    assert length(preds) == length(ctx.positions)

    for {{v, probs}, pos} <- Enum.zip(preds, ctx.positions) do
      assert v >= 0.0 and v <= 1.0
      assert length(probs) == pos.a
      assert_in_delta Enum.sum(probs), 1.0, 1.0e-3
      assert Enum.all?(probs, &(&1 >= 0.0))
    end

    # A different batch size (padding) gives the same answers.
    [{v1, p1}] = Net.predict(ctx.net, [hd(ctx.positions)])
    {v0, p0} = hd(preds)
    assert_in_delta v1, v0, 1.0e-3
    for {a, b} <- Enum.zip(p0, p1), do: assert_in_delta(a, b, 1.0e-3)
  end

  test "a fresh network follows the rules' hint", ctx do
    # Positions are built with the extras' first float per option; read them one option at a time.
    hinted =
      for pos <- ctx.positions,
          floats = for(<<x::float-32-native <- pos.extras>>, do: x),
          flags = floats |> Enum.chunk_every(Encode.extras()) |> Enum.map(&hd/1),
          1.0 in flags,
          do: {pos, Enum.find_index(flags, &(&1 == 1.0))}

    assert length(hinted) >= 10

    preds = Net.predict(ctx.net, Enum.map(hinted, &elem(&1, 0)))

    follows =
      Enum.count(Enum.zip(hinted, preds), fn {{_, i}, {_, probs}} ->
        probs |> Enum.with_index() |> Enum.max_by(&elem(&1, 0)) |> elem(1) == i
      end)

    assert follows / length(hinted) >= 0.8, "followed #{follows} of #{length(hinted)}"
  end

  defp cfg do
    %{
      mode: :rules,
      champion: C.champion(),
      pool: Belief.pool(C.decks()),
      perturb: 0.15,
      keep: 1.0
    }
  end

  test "a training step keeps the parameters finite and lowers the loss on the same batch", ctx do
    %{train: train, held: held} = Trainer.generate(C.decks(), cfg(), 2, workers: 2, seed: 3)
    rows = Enum.take(train ++ held, 48)
    assert length(rows) >= 24

    rows = Trainer.with_beliefs(Belief.init(1), rows)

    me = self()

    out =
      Trainer.fit_policy(ctx.params, rows,
        batch: 4,
        epochs: 4,
        rate: 0.003,
        log: &send(me, {:log, &1})
      )

    assert Map.keys(out) |> Enum.sort() == Map.keys(ctx.params) |> Enum.sort()

    for {k, x} <- out do
      assert Nx.shape(x) == Nx.shape(ctx.params[k])
      assert finite?(x), "#{k} not finite"
    end

    refute out == ctx.params

    losses =
      for _ <- 1..4 do
        assert_receive {:log, "network epoch " <> rest}, 1000
        [_, loss] = Regex.run(~r/loss ([\d.e+-]+)/, rest)
        String.to_float(loss)
      end

    assert List.last(losses) < hd(losses), "losses #{inspect(losses)}"
  end

  test "a server answers three concurrent callers as a direct call would", ctx do
    chunks = Enum.chunk_every(ctx.positions, 5) |> Enum.take(3)
    served = Server.start(ctx.net, batch: 3, wait: 30)

    try do
      results =
        chunks
        |> Enum.map(fn ps -> Task.async(fn -> Server.call(served, :policy, ps) end) end)
        |> Task.await_many(120_000)

      for {ps, got} <- Enum.zip(chunks, results) do
        want = Net.predict(ctx.net, ps)
        assert length(got) == length(want)

        for {{gv, gp}, {wv, wp}} <- Enum.zip(got, want) do
          assert_in_delta gv, wv, 1.0e-3
          for {a, b} <- Enum.zip(gp, wp), do: assert_in_delta(a, b, 1.0e-3)
        end
      end
    after
      Server.stop(served)
    end

    # Once stopped, the net is run directly.
    refute Process.alive?(served.server)
    assert [{_, _}] = Server.call(served, :policy, [hd(ctx.positions)])
  end

  test "the agent plays a whole game against itself with only legal options", ctx do
    [a, b | _] = C.decks()
    opts = C.champion() ++ [entity: ctx.net]

    result =
      Doppelgang.Game.play(
        [a, b],
        [{Doppelgang.Entity.NetTest.Checked, opts}, {Doppelgang.Entity.NetTest.Checked, opts}],
        seed: 5,
        max_decisions: 20_000
      )

    assert result.decisions > 20
    assert %{winner: _} = result.result
    assert_received {:decided, _}
  end

  test "the agent never crashes a game against the champion, as a trophy match", ctx do
    [a, b | _] = C.decks()
    champion = C.champion()
    got = Doppelgang.Trophy.play(a, champion ++ [entity: ctx.net], b, champion, 7, 0)
    assert got in [:win, :loss, :draw]
  end
end
