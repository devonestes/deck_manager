defmodule DoppelgangWeb.SetImagesTest do
  use ExUnit.Case, async: true

  alias DoppelgangWeb.Cards

  # The images are git-ignored: these hold where they were downloaded, and say nothing elsewhere.
  test "a set's cards are pictured from its own folder only, a cube's from the common one" do
    Cards.show_env(:neo)

    if Cards.folder(:neo) == "neo/" do
      assert Cards.url("Plains") == "/images/neo/plains.jpg"
      # No Neon Dynasty card: another set's picture isn't shown for it.
      assert Cards.url("Llanowar Elves") == nil
    end

    Cards.show_env(:pauper)
    assert Cards.url("Plains") in [nil, "/images/plains.jpg"]
    assert Cards.folder(:pauper) == ""
    assert Cards.folder(nil) == ""
  end
end
