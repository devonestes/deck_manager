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

      {name, id} ->
        url = "https://api.scryfall.com/cards/#{id}?format=image&version=normal"
        fetch(url, Path.join(dir, DoppelgangWeb.Cards.token_image(name)), name)
    end)

    :ok
  end

  # Each token Doppelgang makes, with the Scryfall id of a token card that looks like it.
  defp tokens do
    scryfall = @tokens |> File.read!() |> Jason.decode!() |> Map.fetch!("tokens")

    for name <- Doppelgang.Card.tokens() do
      t = Doppelgang.Card.token(name)
      base = String.replace(name, ~r/ \d+\/\d+$/, "")
      colours = Enum.sort(Enum.map(List.wrap(t.colours), &to_string/1))
      named = Enum.filter(scryfall, fn {_, c} -> c["name"] == base end)
      same_colours? = fn {_, c} -> Enum.sort(c["colors"] || []) == colours end

      looks_like? = fn {_, c} = card ->
        same_colours?.(card) and
          (t.power == nil or
             (c["power"] == to_string(t.power) and c["toughness"] == to_string(t.toughness)))
      end

      best = Enum.find(named, looks_like?) || Enum.find(named, same_colours?) || List.first(named)
      {name, best && elem(best, 0)}
    end
  end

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
