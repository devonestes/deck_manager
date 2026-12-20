defmodule Doppelgang.FitTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Deckbuilder, Environment, Fit}

  @flag Path.expand("../fixtures/flags", __DIR__)

  defp flagged_deck(prefix) do
    file = @flag |> File.ls!() |> Enum.find(&String.starts_with?(&1, prefix))
    flag = @flag |> Path.join(file) |> File.read!() |> :erlang.binary_to_term()
    hd(flag.entries).bot[:deck]
  end

  test "abilities that need a colour the deck can't make are worth nothing" do
    engine = Card.get("Surge Engine")
    assert Fit.factor(engine, [:B, :R]) < 0.4
    assert Fit.factor(engine, [:U, :B]) > 0.7
    assert Fit.factor(engine, [:B, :R], true) < Fit.factor(engine, [:B, :R])
  end

  test "a card with nothing the deck can't use keeps its whole rating" do
    for name <- ["Salt Vampire", "Flametongue Kavu", "Mountain"],
        do: assert(Fit.factor(Card.get(name), [:B, :R]) == 1.0)
  end

  test "a black-red pool doesn't play the defender whose abilities need blue" do
    deck = flagged_deck("20261220T130443")

    extra = [
      "Anje's Ravager",
      "Blood Artist",
      "Chainer, Nightmare Adept",
      "Magmakin Artillerist",
      "Reinforced Ronin",
      "Squee, Goblin Nabob",
      "Timeline Culler",
      "Yawgmoth, Thran Physician"
    ]

    names = Enum.uniq(deck ++ extra)
    cards = Enum.map(names, &Card.get/1)
    values = Environment.values(:on_a_stick, cards)

    built = Deckbuilder.build(cards, values, [])
    assert values["Surge Engine"] > 1.5
    refute "Surge Engine" in Enum.map(built.spells, & &1.name)
  end

  test "a blue pool still plays it" do
    engine = Card.get("Surge Engine")
    assert Fit.adjust(%{"Surge Engine" => 2.0}, [engine], [:U])["Surge Engine"] > 1.4
  end

  test "a drafter settled in black and red takes a playable card over the unusable engine" do
    pool =
      Enum.map(
        [
          "Salt Vampire",
          "Flametongue Kavu",
          "Massacre Girl",
          "Stalactite Stalker",
          "Krenko, Tin Street Kingpin",
          "Fear of Being Hunted",
          "Imodane's Recruiter",
          "Carnage, Crimson Chaos",
          "Greasewrench Goblin",
          "Tersa Lightshatter",
          "Kurn, Son of Mogh",
          "Anax, Hardened in the Forge"
        ],
        &Card.get/1
      )

    pack = Enum.map(["Surge Engine", "Blood Artist"], &Card.get/1)
    values = %{"Surge Engine" => 1.8, "Blood Artist" => 1.4}
    {pick, _} = Doppelgang.Draft.pick(pack, pool, values, 0.0, :rand.seed_s(:exsss, 1))
    assert pick.name == "Blood Artist"
  end
end
