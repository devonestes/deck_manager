defmodule DoppelgangWeb.FaceDownImageTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias Doppelgang.Card

  # The images are git-ignored: where they were downloaded, the helper token is shown; elsewhere
  # the plain face. Never the card that lies there.
  test "a manifested card is shown as the helper token, not as itself" do
    card = Card.face_down(Card.get("Grizzly Bears"))
    html = render_component(&DoppelgangWeb.Cards.card/1, card: card)
    refute html =~ ~r/grizzly/i

    if DoppelgangWeb.Cards.url(card.name, true),
      do: assert(html =~ "token-face-down-creature.jpg"),
      else: assert(html =~ "Face-down creature")
  end
end
