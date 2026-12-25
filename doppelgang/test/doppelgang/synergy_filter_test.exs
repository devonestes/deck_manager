defmodule Doppelgang.SynergyFilterTest do
  use ExUnit.Case, async: true

  alias Doppelgang.{Card, Environment}
  alias Doppelgang.Synergy.Filter

  defp attrs(name), do: Filter.attrs(Card.get(name))

  # An option of a requirement as a real card has it, a card that meets it and one that doesn't.
  for {source, base, option, fits, misses} <- [
        {"Doom Blade", :creature, {:not_colour, :B}, "Grizzly Bears", "Bloodghast"},
        {"Blessed Hippogriff", :creature, {:without, :flying}, "Grizzly Bears",
         "Ardenvale Tactician"},
        {"Abandoned Air Temple", :permanent, {:supertype, :basic}, "Forest", "Uncharted Haven"},
        {"Thalia and The Gitrog Monster", :permanent, {:not_supertype, :basic}, "Uncharted Haven",
         "Forest"},
        {"Stern Scolding", :creature, {:max_toughness, 2}, "Grizzly Bears",
         "Striped Riverwinder"},
        {"Surgical Precision", :creature, {:min_toughness, 4}, "Striped Riverwinder",
         "Grizzly Bears"},
        {"Ghostfire Slice", :creature, :multicoloured, "Thalia and The Gitrog Monster",
         "Grizzly Bears"},
        {"Ugin, Eye of the Storms", :creature, :coloured, "Grizzly Bears",
         "Blightsteel Colossus"},
        {"Cut Down", :creature, {:max_total_power_toughness, 5}, "Grizzly Bears",
         "Striped Riverwinder"},
        {"Traxos, Scourge of Kroog", :spell, :historic, "Blightsteel Colossus", "Grizzly Bears"},
        {"Ghalta the Immovable", :creature, :toughness_above_power, "Crystal Barricade",
         "Grizzly Bears"},
        {"Gyruda, Doom of Depths", :permanent, :even_mana_value, "Grizzly Bears",
         "Glistener Elf"},
        {"Door of Destinies", :permanent, :chosen_type, "Grizzly Bears", "Akroma's Memorial"},
        {"Defiler of Vigor", :spell, :permanent, "Grizzly Bears", "Lightning Bolt"}
      ] do
    test "#{inspect(option)} (#{source}): #{fits} fits, #{misses} doesn't" do
      option = unquote(Macro.escape(option))

      written =
        case option do
          {key, value} -> "#{key}: #{inspect(value)}"
          flag -> inspect(flag)
        end

      text = inspect(Card.get(unquote(source)), limit: :infinity)
      assert text =~ written or text =~ inspect(option)
      filter = Filter.from({unquote(base), [option]})
      assert Filter.fits?(attrs(unquote(fits)), filter)
      refute Filter.fits?(attrs(unquote(misses)), filter)
      assert Filter.spec(filter) > 0
    end
  end

  test "a card with flashback is one, a card without isn't" do
    cards = :pauper |> Environment.source() |> Environment.cards()
    with_flashback = Enum.find(cards, &(&1.flashback != nil))
    filter = Filter.from({:card_in_your_graveyard, :any, [:flashback]})
    assert Filter.fits?(Filter.attrs(with_flashback), filter)
    refute Filter.fits?(attrs("Lightning Bolt"), filter)
  end

  test "what isn't understood fits nothing, with whatever else is asked" do
    for options <- [[:commander], [:no_such_option], [{:not_colour, :B}, :no_such_option]] do
      filter = Filter.from({:creature, options})
      assert filter == nil
      refute Filter.fits?(attrs("Grizzly Bears"), filter)
      assert Filter.compat(Filter.any(:creature), filter) == 0.0
    end
  end

  test "how a permanent is just now narrows nothing" do
    plain = Filter.from({:creature, []})

    for option <- [:equipped, :unpaired, :topmost, {:attached_to, {:target, 0}}, {:ids, :entered}] do
      assert Filter.from({:creature, [option]}) == plain
    end

    # A bound counted in the game, and a total among several targets.
    assert Filter.from({:creature, [{:max_toughness, {:count, :any}}]}) == plain
    total = Filter.from({:creature, [{:total_mana_value, 3}]})
    assert Filter.fits?(attrs("Grizzly Bears"), total)
    refute Filter.fits?(attrs("Striped Riverwinder"), total)
  end

  test "something chosen under a wider filter may or may not meet a narrower one" do
    nonblack = Filter.from({:creature, [{:not_colour, :B}]})
    assert Filter.compat(nonblack, nonblack) == 1.0
    assert Filter.compat(Filter.any(:creature), nonblack) == 0.5
    assert Filter.compat(nonblack, Filter.any(:creature)) == 1.0
  end

  test "characteristics put together without the newer ones are still held against a filter" do
    bare = "Forest" |> attrs() |> Map.drop([:supertypes, :flashback])
    refute Filter.fits?(bare, Filter.from({:permanent, [{:supertype, :basic}]}))
    assert Filter.fits?(bare, Filter.from({:permanent, [{:not_supertype, :basic}]}))
    refute Filter.fits?(bare, Filter.from({:permanent, [:historic]}))
    refute Filter.fits?(bare, Filter.from({:permanent, [:flashback]}))
  end

  test "a card taken for no more than a creature is not basic, has no flashback" do
    plain = Filter.plain(attrs("Grizzly Bears"))
    assert plain.supertypes == [] and plain.flashback == false
  end
end
