defmodule DoppelgangWeb.DraftLive do
  use Phoenix.LiveView
  import DoppelgangWeb.Cards

  alias DoppelgangWeb.{DraftSession, Store}

  def mount(_params, _session, socket) do
    case Store.get(:draft) do
      nil ->
        {:ok, push_navigate(socket, to: "/")}

      draft ->
        show_env(Map.get(draft, :cube, :pauper))
        {:ok, assign(socket, draft: draft)}
    end
  end

  def render(assigns) do
    ~H"""
    <header>
      <h1>Draft</h1>
      <span class="pill turn">Pack {DraftSession.round(@draft)}, pick {DraftSession.pick_number(
        @draft
      )}</span>
      <span class="mute">passing {if rem(@draft.round, 2) == 0, do: "left", else: "right"}</span>
      <span class="mute" style="margin-left:auto"><a href="/">home</a></span>
    </header>
    <main class="split">
      <div class="panel" style="--grow:1">
        <h2>Click a card to take it</h2>
        <div class="fit" style={pack_fit(length(DraftSession.pack(@draft)))}>
          <.card
            :for={{c, i} <- Enum.with_index(DraftSession.pack(@draft))}
            card={c}
            click="take"
            value={i}
          />
        </div>
      </div>
      <div class="panel" style="--grow:1.25">
        <h2>
          Your picks ({length(DraftSession.picks(@draft))}) {colour_counts(DraftSession.picks(@draft))}
        </h2>
        <.piles piles={curve(Enum.map(DraftSession.picks(@draft), &{&1, nil}))} />
      </div>
    </main>
    """
  end

  def handle_event("take", %{"id" => i}, socket) do
    draft = DraftSession.take(socket.assigns.draft, String.to_integer(i))
    Store.put(:draft, draft)

    if DraftSession.done?(draft),
      do: {:noreply, push_navigate(socket, to: "/build")},
      else: {:noreply, assign(socket, draft: draft)}
  end

  @doc false
  def sorted(cards) do
    Enum.sort_by(cards, fn c ->
      colours = Doppelgang.Cube.colours(c)

      {Doppelgang.Cube.land?(c), length(colours), Enum.map(colours, &order/1), mana_value(c),
       c.name}
    end)
  end

  # Columns and rows for n cards: at most 8 across.
  defp pack_fit(n) do
    cols = min(max(n, 1), 8)
    "--cols:#{cols};--rows:#{div(max(n, 1) + cols - 1, cols)}"
  end

  attr :piles, :list, required: true
  attr :click, :string, default: nil

  @doc "Cards in columns (from `curve/1`), each card's name line showing, sized to fit."
  def piles(assigns) do
    longest =
      assigns.piles |> Enum.map(fn {_, items} -> length(items) end) |> Enum.max(fn -> 1 end)

    assigns =
      assign(assigns, :fit, "--cols:#{max(length(assigns.piles), 1)};--n:#{max(longest, 1)}")

    ~H"""
    <div class="curve" style={@fit}>
      <div :for={{label, items} <- @piles} class="pile">
        <h3>{label} <span class="mute">({length(items)})</span></h3>
        <.card :for={{c, v} <- items} card={c} click={@click} value={v} />
      </div>
    </div>
    """
  end

  @doc """
  `{card, value}` pairs in columns by mana value (0 only if there are any, 1 to 5, then 6
  and up), lands last, each column in colour order.
  """
  def curve(items) do
    {lands, spells} =
      items |> sorted_indexed() |> Enum.split_with(fn {c, _} -> Doppelgang.Cube.land?(c) end)

    by_value = Enum.group_by(spells, fn {c, _} -> min(mana_value(c), 6) end)

    zero = if Map.has_key?(by_value, 0), do: [{"0", by_value[0]}], else: []
    middle = for v <- 1..5, do: {"#{v}", Map.get(by_value, v, [])}
    six = if Map.has_key?(by_value, 6), do: [{"6+", by_value[6]}], else: []
    land = if lands != [], do: [{"Lands", lands}], else: []
    zero ++ middle ++ six ++ land
  end

  @doc false
  def sorted_indexed(pairs) do
    order =
      pairs |> Enum.map(&elem(&1, 0)) |> sorted() |> Enum.uniq() |> Enum.with_index() |> Map.new()

    Enum.sort_by(pairs, fn {c, i} -> {Map.fetch!(order, c), i} end)
  end

  defp order(c), do: Enum.find_index([:W, :U, :B, :R, :G], &(&1 == c))

  def colour_counts(cards) do
    cards
    |> Enum.reject(&Doppelgang.Cube.land?/1)
    |> Enum.flat_map(&Doppelgang.Cube.colours/1)
    |> Enum.frequencies()
    |> Enum.sort_by(fn {c, _} -> order(c) end)
    |> Enum.map_join("  ", fn {c, n} -> "#{c} #{n}" end)
  end
end
