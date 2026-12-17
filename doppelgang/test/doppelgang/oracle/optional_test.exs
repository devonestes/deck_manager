defmodule Doppelgang.Oracle.OptionalTest do
  use ExUnit.Case, async: true

  alias Doppelgang.Oracle.{Object, Optional}

  test "the action: a cost, something sacrificed, or an effect" do
    assert {:ok, %Optional{action: {:pay, {:mana, [2, {:hybrid, :W, :B}]}}}, []} =
             Optional.read(["you may pay {2}{W/B}"])

    assert {:ok, %Optional{action: {:pay, {:energy, 2}}}, []} =
             Optional.read(["you may pay {E}{E}"])

    assert {:ok, %Optional{action: {:collect_evidence, 4}, then: "create a token"}, []} =
             Optional.read(["you may collect evidence 4", "if you do, create a token"])

    assert {:ok, %Optional{action: {:pay, {:life, 2}}}, []} =
             Optional.read(["you may pay 2 life"])

    assert {:ok, %Optional{action: {:sacrifice, %Object{determiner: :a, other: true}}}, []} =
             Optional.read(["you may sacrifice another creature"])

    assert {:ok,
            %Optional{
              action:
                {:remove_counter_each, :p1p1, 2,
                 %Object{determiner: :a, qualifiers: [controller: :you]}}
            },
            []} =
             Optional.read([
               "you may remove a +1/+1 counter from each of two creatures you control"
             ])

    # Sacrificing a particular object is an ordinary effect.
    assert {:ok, %Optional{action: {:effect, "sacrifice ~"}}, []} =
             Optional.read(["you may sacrifice ~"])

    assert {:ok, %Optional{action: {:effect, "draw a card"}}, []} =
             Optional.read(["you may draw a card"])

    assert {:ok, %Optional{action: {:effect, "pay any amount of {E}"}}, []} =
             Optional.read(["you may pay any amount of {E}"])
  end

  test "what happens if you do, if you don't, and a reflexive ability" do
    assert {:ok, %Optional{then: "draw a card", otherwise: nil, reflexive: false},
            ["gain 1 life"]} =
             Optional.read(["you may discard a card", "if you do, draw a card", "gain 1 life"])

    assert {:ok, %Optional{then: nil, otherwise: "create a Servo"}, []} =
             Optional.read(["you may put a +1/+1 counter on ~", "if you don't, create a Servo"])

    assert {:ok, %Optional{then: "draw", otherwise: "discard"}, []} =
             Optional.read(["you may pay {1}", "if you do, draw", "if you don't, discard"])

    assert {:ok, %Optional{then: "~ deals 2 damage to any target", reflexive: true}, []} =
             Optional.read([
               "you may sacrifice a creature",
               "when you do, ~ deals 2 damage to any target"
             ])
  end

  test "only \"you may\"" do
    assert Optional.read(["draw a card"]) == :error
    assert Optional.read([]) == :error
  end
end
