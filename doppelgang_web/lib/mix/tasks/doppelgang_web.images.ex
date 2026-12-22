defmodule Mix.Tasks.DoppelgangWeb.Images do
  @shortdoc "Download card images for the web table, once"
  @moduledoc """
      mix doppelgang_web.images

  Downloads a Scryfall image for every card Doppelgang knows, and every
  token its cards make, into `priv/static/images/` (git-ignored), so the
  table works offline. Card image links come from
  `../data/scryfall/oracle_cards.json`; tokens are matched by name, colours
  and power/toughness among the token cards in
  `../data/scryfall/token_parts.json` and fetched by Scryfall id. Images
  already downloaded are skipped.
  """

  use Mix.Task

  @oracle Path.expand("../../../../data/scryfall/oracle_cards.json", __DIR__)
  @tokens Path.expand("../../../../data/scryfall/token_parts.json", __DIR__)

  @impl Mix.Task
  def run(_args) do
    Application.ensure_all_started(:req)
    dir = Path.join(File.cwd!(), "priv/static/images")
    File.mkdir_p!(dir)

    urls =
      @oracle
      |> File.read!()
      |> Jason.decode!()
      |> Enum.reduce(%{}, fn c, acc ->
        face = List.first(c["card_faces"] || []) || %{}
        url = (c["image_uris"] || face["image_uris"] || %{})["normal"]

        acc
        |> Map.put_new(c["name"], url)
        |> then(&if face["name"], do: Map.put_new(&1, face["name"], url), else: &1)
      end)

    names = Doppelgang.Card.known()
    missing = Enum.reject(names, &File.exists?(Path.join(dir, DoppelgangWeb.Cards.image(&1))))
    Mix.shell().info("#{length(names)} cards, #{length(missing)} to download")

    for name <- missing do
      case urls[name] do
        # Newer than the local Scryfall data: ask Scryfall by name.
        nil -> fetch(named(name), Path.join(dir, DoppelgangWeb.Cards.image(name)), name)
        url -> fetch(url, Path.join(dir, DoppelgangWeb.Cards.image(name)), name)
      end
    end

    tokens()
    |> Enum.reject(fn {name, _} ->
      File.exists?(Path.join(dir, DoppelgangWeb.Cards.token_image(name)))
    end)
    |> Enum.each(fn
      {name, nil} ->
        Mix.shell().info("no token card for #{name}")

      # A token that is a copy of a card ("a Gingerbrute token").
      {name, {:card, card}} ->
        fetch(named(card), Path.join(dir, DoppelgangWeb.Cards.token_image(name)), name)

      {name, {id, face}} ->
        url = "https://api.scryfall.com/cards/#{id}?format=image&version=normal&face=#{face}"
        fetch(url, Path.join(dir, DoppelgangWeb.Cards.token_image(name)), name)
    end)

    :ok
  end

  # Each token Doppelgang makes, with the Scryfall id of a token card that looks like it.
  defp tokens do
    scryfall = @tokens |> File.read!() |> Jason.decode!() |> Map.fetch!("tokens")

    for name <- Doppelgang.Card.tokens() do
      t = Doppelgang.Card.token(name)
      base = base_name(name)
      colours = Enum.sort(Enum.map(List.wrap(t.colours), &to_string/1))

      named =
        for {id, c} <- scryfall,
            face <- face_of(c["name"], base),
            do: {{id, face}, c}

      # Not among the cached tokens (they come from the deck manager's decklists): ask
      # Scryfall for token cards of that name.
      named = if named == [], do: search_tokens(base), else: named

      same_colours? = fn {_, c} -> Enum.sort(c["colors"] || []) == colours end

      looks_like? = fn {_, c} = card ->
        same_colours?.(card) and
          (not is_integer(t.power) or
             (c["power"] == to_string(t.power) and c["toughness"] == to_string(t.toughness)))
      end

      # Its keywords written on the token card ("Lifelink"), when the size and colours don't
      # pick one out.
      same_keywords? = fn {_, c} ->
        text = String.downcase(c["oracle_text"] || "")
        Enum.all?(List.wrap(t.keywords), &String.contains?(text, to_string(&1)))
      end

      best =
        Enum.find(named, looks_like?) ||
          Enum.find(named, &(same_colours?.(&1) and same_keywords?.(&1))) ||
          Enum.find(named, same_colours?) || Enum.find(named, same_keywords?) ||
          List.first(named)

      {name, (best && elem(best, 0)) || (Doppelgang.Card.card?(base) && {:card, base}) || nil}
    end
  end

  # A token's name without what Doppelgang adds to it: its size ("X/X Illusion",
  # "Spirit 1/1"), its size and colours ("Spirit 1/1 black and white"), its keywords
  # ("Phyrexian Wurm with lifelink") and "Token".
  # What lies face down is pictured by Duskmourn's "Manifest" helper card.
  defp base_name("Face-down creature"), do: "Manifest"

  defp base_name(name) do
    name
    |> String.replace(~r/^[\dX*]+\/[\dX*]+ /, "")
    |> String.replace(~r/( [\dX*]+\/[\dX*]+)+( (white|blue|black|red|green|colorless|and))*$/, "")
    |> String.replace(~r/ with\b.*$/, "")
    |> String.replace(~r/ Token$/, "")
  end

  # Which face of a Scryfall token card ("Incubator // Phyrexian") is named `base`.
  defp face_of(scryfall_name, base) do
    case String.split(scryfall_name || "", " // ") do
      [^base | _] -> ["front"]
      [_, ^base] -> ["back"]
      _ -> []
    end
  end

  # By name, else by creature type: a named token ("Koma's Coil") is a Serpent to Doppelgang.
  defp search_tokens("Manifest" = base),
    do: search_tokens(base, ~s(layout:token !"Manifest" set:tdsk include:extras))

  defp search_tokens(base) do
    case search_tokens(base, ~s(t:token !"#{base}")) do
      [] ->
        for {{id, _}, c} <- search_tokens(base, ~s(t:token t:"#{base}")), do: {{id, "front"}, c}

      found ->
        found
    end
  end

  defp search_tokens(base, q) do
    Process.sleep(100)
    query = URI.encode_query(q: q, unique: "prints")

    case Req.get("https://api.scryfall.com/cards/search?" <> query,
           headers: [{"user-agent", "doppelgang-table/0.1"}, {"accept", "application/json"}],
           retry: :transient
         ) do
      {:ok, %{status: 200, body: %{"data" => cards}}} ->
        for c <- cards,
            face <- face_of(c["name"], base) |> default_face(q),
            do: {{c["id"], face}, c}

      _ ->
        []
    end
  end

  # A search by type keeps every token it finds, whatever its name.
  defp default_face([], "t:token t:" <> _), do: ["front"]
  defp default_face(faces, _q), do: faces

  defp named(name),
    do:
      "https://api.scryfall.com/cards/named?" <>
        URI.encode_query(exact: name, format: "image", version: "normal")

  defp fetch(url, path, name) do
    # Scryfall asks for 50-100 ms between requests.
    Process.sleep(100)

    case Req.get(url,
           headers: [{"user-agent", "doppelgang-table/0.1"}, {"accept", "*/*"}],
           retry: :transient
         ) do
      {:ok, %{status: 200, body: body}} -> File.write!(path, body)
      other -> Mix.shell().info("#{name}: #{inspect(other, limit: 3)}")
    end
  end
end
