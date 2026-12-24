defmodule Doppelgang.NextReadableATest do
  # The cards of `priv/cards/next_readable.txt` (first batches) held against their oracle text.
  use ExUnit.Case, async: true

  import Doppelgang.Scenario
  import Doppelgang.Table

  alias Doppelgang.{Card, Oracle}

  test "an ability that returns its card from the graveyard to the hand works only from there" do
    {s, a, _} = table()
    s = lands(s, a, "Plains", 3)
    {ghoul, s} = in_graveyard(s, a, "Blessed Ghoul")
    assert {:activate_in_graveyard, ghoul, 0} in options(s)
    s = s |> act!({:activate_in_graveyard, ghoul, 0}) |> pay() |> resolve()
    assert "Blessed Ghoul" in hand(s, a)

    {_, s} = put(s, a, "Blessed Ghoul")
    {on_field, _} = {mine(s, a, "Blessed Ghoul") |> hd() |> Map.fetch!(:id), nil}
    refute Enum.any?(options(s), &match?({:activate, ^on_field, _}, &1))
  end

  test "a token's name keeps a legendary card's first word" do
    assert %{"Ajani's Pridemate" => token} = tokens("Ajani Resolute")
    assert token.power == 2
  end

  test "Aerith Gainsborough's counters are counted as she died" do
    {s, a, _} = table()
    {aerith, s} = put(s, a, "Aerith Gainsborough")
    {other, s} = put(s, a, "Adanto Vanguard")
    {_, s} = put(s, a, "Adelbert Steiner")
    s = %{s | battlefield: Enum.map(s.battlefield, &add_counters(&1, aerith, 3))}

    s = %{
      s
      | battlefield:
          Enum.map(s.battlefield, &if(&1.id == aerith, do: %{&1 | damage: 9}, else: &1))
    }

    s = s |> act!(:pass) |> finish()
    # Adanto Vanguard isn't legendary; Adelbert Steiner is.
    assert counters(s, other, :p1p1) == 0
    [steiner] = mine(s, a, "Adelbert Steiner")
    assert counters(s, steiner.id, :p1p1) == 3
  end

  test "Barrow-Blade takes all abilities from a creature that blocks its creature" do
    {s, a, b} = start()
    {rex, s} = put(s, a, "Balamb T-Rexaur")
    {_, s} = put(s, a, "Barrow-Blade", attached_to: rex)
    {ahriman, s} = put(s, b, "Ahriman")
    s = s |> to_attacks() |> attack([rex]) |> block([{ahriman, rex}]) |> finish_combat()
    assert on_battlefield?(s, rex)
    refute on_battlefield?(s, ahriman)
  end

  test "Beast Within gives its target's controller the Beast" do
    {s, a, b} = table()
    {ring, s} = put(s, b, "Mind Stone")
    {beast, s} = give(s, a, "Beast Within")
    s = s |> lands(a, "Forest", 3) |> cast(beast, [{:permanent, ring}]) |> resolve()
    assert length(mine(s, b, "Beast 3/3")) == 1
    assert mine(s, a, "Beast 3/3") == []
  end

  test "Clive's Hideaway lets its exiled card be played free with four legendary creatures" do
    {s, a, _} = table()

    legends = [
      "Aerith Gainsborough",
      "Adelbert Steiner",
      "Bartolomé del Presidio",
      "Ambrosia Whiteheart"
    ]

    {_, s} = put_all(s, a, legends)
    {_, s} = on_top(s, a, "Archive Dragon")
    {hideaway, s} = give(s, a, "Clive's Hideaway")
    s = act!(s, {:play_land, hideaway})
    s = finish(s)
    s = lands(s, a, "Plains", 2)
    [%{id: land}] = mine(s, a, "Clive's Hideaway")

    s =
      s
      |> act!({:activate, land, 1})
      |> pay()
      |> finish(&(Enum.find(&1.options, fn o -> o == :yes end) || hd(&1.options)))

    assert length(mine(s, a, "Archive Dragon")) == 1
  end

  defp add_counters(o, id, n) when o.id == id, do: %{o | counters: %{p1p1: n}}
  defp add_counters(o, _, _), do: o

  defp tokens(name) do
    text = Card.get(name) |> Map.fetch!(:name) |> then(&raw/1)
    {:ok, _card, tokens} = Oracle.parse(text)
    tokens
  end

  defp raw(name) do
    "priv/cards/next_readable.txt"
    |> File.read!()
    |> String.split(~r/\n\s*\n/, trim: true)
    |> Enum.find(&String.starts_with?(&1, name <> " "))
  end
end
