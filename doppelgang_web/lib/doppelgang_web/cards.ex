defmodule DoppelgangWeb.Cards do
  @moduledoc "How the table shows a card: its image, or a text face for a card without one."
  use Phoenix.Component

  alias Doppelgang.{Card, Environment}

  @doc "The image file for a card name, under /images."
  def image(name) do
    (name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> String.trim("-")) <>
      ".jpg"
  end

  @doc "The image file for a token's name (kept apart from cards of the same name)."
  def token_image(name), do: image("token " <> name)

  @doc """
  From here on this page shows the cards of `env`: a retail set's as that set printed them,
  where its images were downloaded (`mix doppelgang_web.images <set>`, in a folder of its own),
  and never another set's. A cube's cards have one image each, whatever set it's from.
  """
  def show_env(env) do
    Process.put({__MODULE__, :printed}, Doppelgang.Cube.printed(env))
    Process.put({__MODULE__, :folder}, folder(env))
  end

  @doc "A card's name on this page: with the one it was printed under, where the cube's list has it by that."
  def name(name) do
    case Process.get({__MODULE__, :printed}, %{}) do
      %{^name => printed} -> "#{name} (#{printed})"
      _ -> name
    end
  end

  @doc "The folder of an environment's images, under the images (`\"\"`: that folder itself)."
  def folder(env) do
    if env != nil and Environment.kind(env) == :set and MapSet.size(files("#{env}/")) > 0,
      do: "#{env}/",
      else: ""
  end

  @doc "The image's URL, or nil if it wasn't downloaded."
  def url(name, token? \\ false) do
    folder = Process.get({__MODULE__, :folder}, "")
    files = files(folder)

    # A token that's a copy of a card looks like that card.
    names = if token?, do: [token_image(name), image(name)], else: [image(name)]
    if file = Enum.find(names, &(&1 in files)), do: "/images/" <> folder <> file
  end

  defp list(dir) do
    case File.ls(dir) do
      {:ok, files} -> files
      _ -> []
    end
  end

  # The downloaded images, listed again when the folder changes (`mix doppelgang_web.images`
  # while the table runs).
  defp files(folder) do
    dir = Path.join(Application.app_dir(:doppelgang_web, "priv/static/images"), folder)
    # No folder: none downloaded yet, and every card is shown as text.
    changed = with {:ok, %{mtime: time}} <- File.stat(dir), do: time

    case :persistent_term.get({__MODULE__, :files, folder}, nil) do
      {^changed, files} ->
        files

      _ ->
        files = MapSet.new(list(dir))
        :persistent_term.put({__MODULE__, :files, folder}, {changed, files})
        files
    end
  end

  attr :card, Card, required: true
  attr :class, :string, default: ""
  attr :click, :string, default: nil
  attr :value, :any, default: nil
  attr :token, :boolean, default: false
  attr :rest, :global
  slot :inner_block

  @doc "A card face: its image if there is one, else its name, cost, type and text."
  def card(assigns) do
    # A manifested card is a card, but pictured by a helper token.
    token? = assigns.token or Map.get(assigns.card, :face_down, false)
    assigns = assign(assigns, :src, url(assigns.card.name, token?))

    ~H"""
    <div
      class={"card #{@class}"}
      data-zoom={@src}
      phx-click={@click}
      phx-value-id={@value}
      title={name(@card.name)}
      {@rest}
    >
      <img :if={@src} src={@src} alt={@card.name} loading="lazy" />
      <div :if={!@src} class="frame">
        <b>{name(@card.name)}</b>
        <span>{cost(@card)}</span>
        <span>{type_line(@card)}</span>
        <span :if={@card.power}>{@card.power}/{@card.toughness}</span>
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  @doc "A card's mana cost as text, such as {2}{G}{G}."
  def cost(%Card{mana_cost: cost}) do
    Enum.map_join(List.wrap(cost), &symbol/1)
  end

  def symbol(n) when is_integer(n), do: "{#{n}}"
  def symbol({:hybrid, a, b}), do: "{#{a}/#{b}}"
  def symbol({:phyrexian, {:hybrid, a, b}}), do: "{#{a}/#{b}/P}"
  def symbol({:phyrexian, c}), do: "{#{c}/P}"
  def symbol(c) when is_atom(c), do: "{#{c}}"
  def symbol(other), do: "{#{inspect(other)}}"

  @doc "Mana value (202.3): X counts as 0."
  def mana_value(%Card{mana_cost: cost}) do
    Enum.reduce(List.wrap(cost), 0, fn
      n, acc when is_integer(n) -> acc + n
      :X, acc -> acc
      _, acc -> acc + 1
    end)
  end

  def type_line(%Card{} = c) do
    sub = if c.subtypes == [], do: "", else: " — " <> Enum.map_join(c.subtypes, " ", &cap/1)
    Enum.map_join(c.supertypes ++ c.types, " ", &cap/1) <> sub
  end

  defp cap(a), do: a |> to_string() |> String.replace("_", " ") |> String.capitalize()
end
