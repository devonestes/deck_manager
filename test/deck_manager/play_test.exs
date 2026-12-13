defmodule DeckManager.PlayTest do
  use ExUnit.Case, async: true

  alias DeckManager.Play
  alias DeckManager.Play.{Player, Policy}

  defmodule AlwaysKeep do
    @behaviour Policy
    def init(opts), do: Keyword.get(opts, :calls, 0)
    def decide(_d, _view, n), do: {true, n + 1}
  end

  describe "Player" do
    test "hands off only the kinds with a non-Forge policy" do
      {:ok, p} =
        Player.start_link(
          name: "p0",
          policies: %{"mulligan" => AlwaysKeep, "priority" => Policy.Forge}
        )

      assert Player.handoff(p) == ["mulligan"]
    end

    test "asks the kind's policy, and Forge for kinds it has none for" do
      {:ok, p} = Player.start_link(name: "p0", policies: %{mulligan: AlwaysKeep})

      assert Player.decide(p, %{"kind" => "mulligan"}, %{}) == {true, AlwaysKeep}
      assert Player.decide(p, %{"kind" => "block"}, %{}) == {:forge, Policy.Forge}
    end

    test "remembers opposing cards it has seen, never its own" do
      {:ok, p} = Player.start_link(name: "p0")

      view = %{
        "opponent" => %{
          "battlefield" => [%{"name" => "Mabel's Mettle"}],
          "graveyard" => [%{"name" => "Fell"}],
          "hand_count" => 4
        },
        "me" => %{"hand" => [%{"name" => "Forest"}]},
        "stack" => [
          %{"card" => "Shore Up", "controller" => "p1"},
          %{"card" => "Pearl of Wisdom", "controller" => "p0"}
        ]
      }

      Player.decide(p, %{"kind" => "priority"}, view)
      assert Enum.sort(Player.memory(p).seen) == ["Fell", "Mabel's Mettle", "Shore Up"]
    end
  end

  describe "Policy.Random" do
    defp decide(d), do: Policy.Random.decide(d, %{}, Policy.Random.init(seed: 3)) |> elem(0)

    test "picks one priority option by id" do
      d = %{"kind" => "priority", "options" => [%{"id" => "pass"}, %{"id" => "4:0"}]}
      assert decide(d) in ["pass", "4:0"]
    end

    test "chooses between min and max distinct ids" do
      options = for i <- 1..6, do: %{"id" => i}
      ids = decide(%{"kind" => "targets", "options" => options, "min" => 1, "max" => 2})
      assert length(ids) in 1..2
      assert ids == Enum.uniq(ids)
      assert Enum.all?(ids, &(&1 in 1..6))
    end

    test "attacks only with listed creatures at a listed defender" do
      options = for i <- 1..5, do: %{"id" => i, "defenders" => ["p1"]}
      attacks = decide(%{"kind" => "attack", "options" => options})
      assert Enum.all?(attacks, &(&1.attacker in 1..5 and &1.defender == "p1"))
    end

    test "blocks only attackers the blocker may block" do
      options = [%{"id" => 7, "can_block" => [1, 2]}, %{"id" => 8, "can_block" => []}]
      blocks = decide(%{"kind" => "block", "options" => options})
      assert Enum.all?(blocks, &(&1.blocker == 7 and &1.attacker in [1, 2]))
    end

    test "orders every trigger" do
      options = for i <- 0..2, do: %{"id" => i}
      order = decide(%{"kind" => "trigger_order", "options" => options, "min" => 3, "max" => 3})
      assert Enum.sort(order) == [0, 1, 2]
    end

    test "chooses one spell by id" do
      d = %{"kind" => "choose_spell", "options" => [%{"id" => 0}, %{"id" => 1}]}
      assert decide(d) in [0, 1]
    end

    test "splits scry cards between top and bottom" do
      options = for i <- 1..3, do: %{"id" => i}
      split = decide(%{"kind" => "scry", "options" => options})
      assert Enum.sort(split["top"] ++ split["bottom"]) == [1, 2, 3]
    end
  end

  test "named policy sets" do
    assert Play.policies("forge") == %{}
    assert Map.keys(Play.policies("random")) |> Enum.sort() == Enum.sort(Play.kinds())
    assert_raise ArgumentError, fn -> Play.policies("nope") end
  end

  test "a built deck becomes card counts with basics" do
    deck = %{spells: [], lands: [], basics: [{"Forest", 9}, {"Island", 8}]}
    assert Play.cards(deck) == %{"Forest" => 9, "Island" => 8}
  end
end
