defmodule Mix.Tasks.Jumpstart.Moxfield do
  @shortdoc "Tag the battle box's Moxfield deck with each card's pack"

  @moduledoc """
  Writes `jumpstart/battle_box_tagged.txt`: your Moxfield battle-box deck with
  every card tagged by its pack (`#W-Legion`, `#B-Grave-Robbers`, …) and on a
  printing you own, and lands tagged `#Lands`. Paste it into the deck's Bulk Edit, replacing everything,
  then group the deck by tags.

      mix download             # refresh decks/jumpstart_battle_box.txt first
      mix jumpstart.moxfield

  Only packs marked `owned = y` (and in the box) are tagged. See
  `DeckManager.Jumpstart.MoxfieldTags`.
  """

  use Mix.Task

  alias DeckManager.Jumpstart.MoxfieldTags

  @out "jumpstart/battle_box_tagged.txt"

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")
    result = MoxfieldTags.build()

    File.write!(@out, Enum.join(result.lines, "\n") <> "\n")
    Mix.shell().info("Wrote #{length(result.lines)} lines to #{@out}")

    if result.untagged != [] do
      Mix.shell().info("\nIn the deck but in no owned pack (left untagged):")
      Enum.each(result.untagged, &Mix.shell().info("  " <> &1))
    end

    if result.shared != [] do
      Mix.shell().info(
        "\nShared by two packs, one printing (Moxfield counts these in both packs):"
      )

      Enum.each(result.shared, &Mix.shell().info("  " <> &1))
    end

    if result.unowned != [] do
      Mix.shell().info("\nNo free copy in your collection (kept the deck's printing):")
      Enum.each(result.unowned, &Mix.shell().info("  " <> &1))
    end

    if result.missing != %{} do
      Mix.shell().info("\nIn an owned pack but not in the deck:")
      Enum.each(result.missing, fn {name, n} -> Mix.shell().info("  #{n} #{name}") end)
    end
  end
end
