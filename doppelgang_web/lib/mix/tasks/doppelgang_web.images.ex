defmodule Mix.Tasks.DoppelgangWeb.Images do
  @shortdoc "Download card images for the web table, once"
  @moduledoc """
      mix doppelgang_web.images
      mix doppelgang_web.images neo

  Downloads a Scryfall image for every card Doppelgang knows, and every
  token its cards make, into `priv/static/images/` (git-ignored), so the
  table works offline. Card image links come from
  `../data/scryfall/oracle_cards.json`; tokens are matched by name, colours
  and power/toughness among the token cards in
  `../data/scryfall/token_parts.json` and fetched by Scryfall id. Images
  already downloaded are skipped.

  With a retail set, every image is of that set's own printing, into `priv/static/images/<set>/`:
  each card of its boosters (both faces of a double-faced one) and each token they make, among
  the set's token cards. Which printings those are comes from MTGJSON
  (`Doppelgang.SetImport.printings/2`). A card or token the set has no picture of is named and
  left out, never pictured by another set's; the task fails if there are any. Cards that are
  only in such a set aren't downloaded without it.
  """

  use Mix.Task

  alias Doppelgang.{CardSet, Cube, Decks, Environment, SetImport}
  alias DoppelgangWeb.Cards

  @oracle Path.expand("../../../../data/scryfall/oracle_cards.json", __DIR__)
  @tokens Path.expand("../../../../data/scryfall/token_parts.json", __DIR__)

  @agent {"user-agent", "doppelgang-table/0.1"}

  @impl Mix.Task
  def run([name]) do
    Application.ensure_all_started(:req)
    env = Environment.parse!(name)
    if Environment.kind(env) != :set, do: Mix.raise("#{name} is a cube, not a set")
    set = Environment.set(env)
    data = SetImport.load(String.upcase(name), set.booster)
    dir = Path.join([File.cwd!(), "priv/static/images", name])
    File.mkdir_p!(dir)

    printings = SetImport.printings(data, set.booster)
    # A card in two parts on one face ("A // B": adventures, towns) is known here by its first.
    printings =
      printings
      |> Map.new(fn {n, p} -> {n |> String.split(" // ") |> hd(), p} end)
      |> Map.merge(printings)

    cards = CardSet.cards(set)

    faces =
      Enum.flat_map(cards, fn card ->
        case printings[card.name] do
          nil ->
            [{Cards.image(card.name), card.name, nil}]

          %{id: id, back: nil} ->
            [{Cards.image(card.name), card.name, {id, "front"}}]

          %{id: id, back: back} ->
            [
              {Cards.image(card.name), card.name, {id, "front"}},
              {Cards.image(back), back, {id, "back"}}
            ]
        end
      end)

    printed = SetImport.token_cards(data)

    tokens =
      for token <- made_by(cards) do
        base = base_name(token)
        named = Enum.filter(printed, fn {_, c} -> c["name"] == base end)
        {Cards.token_image(token), "token " <> token, best(Doppelgang.Card.token(token), named)}
      end

    wanted = faces ++ tokens
    missing = Enum.reject(wanted, fn {file, _, _} -> File.exists?(Path.join(dir, file)) end)
    Mix.shell().info("#{length(wanted)} images, #{length(missing)} to download")

    for {file, _, {id, face}} = image <- missing,
        do: fetch(by_id(id, face), Path.join(dir, file), elem(image, 1))

    left = fn ->
      Enum.reject(wanted, fn {file, _, _} -> File.exists?(Path.join(dir, file)) end)
    end

    # The set has no picture of these: another printing's stands in, and is named.
    for {file, what, _} <- left.() do
      case stand_in(what) do
        nil ->
          :ok

        {url, of} ->
          fetch(url, Path.join(dir, file), what)
          Mix.shell().info("#{what}: pictured by #{of}")
      end
    end

    case left.() do
      [] -> :ok
      left -> Mix.raise("no image at all for #{Enum.map_join(left, ", ", &elem(&1, 1))}")
    end
  end

  def run([]) do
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

    names = Doppelgang.Card.core() -- only_in_sets(dir)
    missing = Enum.reject(names, &File.exists?(Path.join(dir, Cards.image(&1))))
    Mix.shell().info("#{length(names)} cards, #{length(missing)} to download")

    for name <- missing do
      case urls[name] do
        # Newer than the local Scryfall data: ask Scryfall by name.
        nil -> fetch(named(name), Path.join(dir, Cards.image(name)), name)
        url -> fetch(url, Path.join(dir, Cards.image(name)), name)
      end
    end

    tokens()
    |> Enum.reject(fn {name, _} ->
      File.exists?(Path.join(dir, Cards.token_image(name)))
    end)
    |> Enum.each(fn
      {name, nil} ->
        Mix.shell().info("no token card for #{name}")

      # A token that is a copy of a card ("a Gingerbrute token").
      {name, {:card, card}} ->
        fetch(named(card), Path.join(dir, Cards.token_image(name)), name)

      {name, {id, face}} ->
        fetch(by_id(id, face), Path.join(dir, Cards.token_image(name)), name)
    end)

    :ok
  end

  # Another printing's picture of a card or token (its address, and what it is), the likest there is.
  defp stand_in("token " <> token) do
    base = base_name(token)

    case best(Doppelgang.Card.token(token), search_tokens(base)) do
      {id, face} -> {by_id(id, face), "another set's #{base}"}
      nil -> if Doppelgang.Card.card?(base), do: {named(base), "the card #{base}"}
    end
  end

  defp stand_in(card), do: {named(card), "another printing"}

  # The cards of the sets whose own images are here that no cube or deck has.
  defp only_in_sets(dir) do
    {sets, cubes} = Enum.split_with(Environment.all(), &(Environment.kind(&1) == :set))
    sets = Enum.filter(sets, &File.dir?(Path.join(dir, to_string(&1))))
    elsewhere = Enum.flat_map(cubes, &Cube.names/1) ++ Enum.flat_map(Decks.names(), &Decks.get/1)
    names = for set <- sets, card <- CardSet.cards(Environment.set(set)), do: card.name
    names -- elsewhere
  end

  # The tokens these cards (and their other faces) make, by name.
  defp made_by(cards) do
    tokens = MapSet.new(Doppelgang.Card.core_tokens())

    cards
    |> Enum.flat_map(&[&1 | other_faces(&1)])
    |> Enum.flat_map(&strings(Map.drop(Map.from_struct(&1), [:name, :text])))
    |> Enum.filter(&(&1 in tokens))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp other_faces(card) do
    others = [card.back, card.modal_face, card.spell_face && elem(card.spell_face, 1)]
    for name <- others, name != nil, do: Doppelgang.Card.get_any(name)
  end

  defp strings(term) when is_binary(term), do: [term]
  defp strings(term) when is_list(term), do: Enum.flat_map(term, &strings/1)
  defp strings(term) when is_tuple(term), do: term |> Tuple.to_list() |> strings()
  defp strings(%_{} = term), do: term |> Map.from_struct() |> strings()
  defp strings(term) when is_map(term), do: term |> Map.to_list() |> strings()
  defp strings(_term), do: []

  defp by_id(id, face),
    do: "https://api.scryfall.com/cards/#{id}?format=image&version=normal&face=#{face}"

  # Each token Doppelgang makes, with the Scryfall id of a token card that looks like it.
  defp tokens do
    scryfall = @tokens |> File.read!() |> Jason.decode!() |> Map.fetch!("tokens")

    for name <- Doppelgang.Card.core_tokens() do
      t = Doppelgang.Card.token(name)
      base = base_name(name)

      named =
        for {id, c} <- scryfall,
            face <- face_of(c, base),
            do: {{id, face}, c}

      # Not among the cached tokens (they come from the deck manager's decklists): ask
      # Scryfall for token cards of that name.
      named = if named == [], do: search_tokens(base), else: named

      best = best(t, named)
      {name, best || (Doppelgang.Card.card?(base) && {:card, base}) || nil}
    end
  end

  # Which of the token cards of its name (`{id, card}`) looks like the token: the id, or nil.
  defp best(t, named) do
    colours = Enum.sort(Enum.map(List.wrap(t.colours), &to_string/1))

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

      # (Those with something to them, `{:crew_power, 2}`, aren't written that way on the card.)
      for k <- List.wrap(t.keywords), is_atom(k), reduce: true do
        all? -> all? and String.contains?(text, k |> to_string() |> String.replace("_", " "))
      end
    end

    # An X/X token, whose size its card shows as stars.
    any_size? = fn {_, c} = card ->
      not is_integer(t.power) and same_colours?.(card) and String.contains?(c["power"] || "", "*")
    end

    found =
      Enum.find(named, any_size?) || Enum.find(named, &(looks_like?.(&1) and same_keywords?.(&1))) ||
        Enum.find(named, looks_like?) ||
        Enum.find(named, &(same_colours?.(&1) and same_keywords?.(&1))) ||
        Enum.find(named, same_colours?) || Enum.find(named, same_keywords?) ||
        List.first(named)

    found && elem(found, 0)
  end

  # A token's name without what Doppelgang adds to it: its size ("X/X Illusion",
  # "Spirit 1/1"), its size and colours ("Spirit 1/1 black and white"), its keywords
  # ("Phyrexian Wurm with lifelink"), "Token", and the number that tells apart two of one name
  # ("Bird 100310912", "X/X Spirit of size 35255385"). A role's card is named without "Role".
  # What lies face down is pictured by Duskmourn's "Manifest" helper card.
  defp base_name("Face-down creature"), do: "Manifest"

  defp base_name(name) do
    name
    |> String.replace(~r/ \d{5,}\b.*$/, "")
    |> String.replace(~r/ of size\b.*$/, "")
    |> String.replace(~r/^[\dX*]+\/[\dX*]+ /, "")
    |> String.replace(~r/ with\b.*$/, "")
    |> String.replace(~r/( [\dX*]+\/[\dX*]+)+( (white|blue|black|red|green|colorless|and))*$/, "")
    |> String.replace(~r/ Role$/, "")
    |> String.replace(~r/ Token$/, "")
  end

  # Which face of a Scryfall token card ("Incubator // Phyrexian") is named `base`.
  # Two on one face (the Roles, "Wicked // Cursed") have one picture, its front.
  defp face_of(card, base) do
    case String.split(card["name"] || "", " // ") do
      [^base | _] -> ["front"]
      [_, ^base] -> if card["layout"] == "flip", do: ["front"], else: ["back"]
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
           headers: [@agent, {"accept", "application/json"}],
           retry: :transient
         ) do
      {:ok, %{status: 200, body: %{"data" => cards}}} ->
        for c <- cards,
            face <- face_of(c, base) |> default_face(q),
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
           headers: [@agent, {"accept", "*/*"}],
           retry: :transient
         ) do
      {:ok, %{status: 200, body: body}} -> File.write!(path, body)
      other -> Mix.shell().info("#{name}: #{inspect(other, limit: 3)}")
    end
  end
end
