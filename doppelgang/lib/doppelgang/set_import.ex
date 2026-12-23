defmodule Doppelgang.SetImport do
  @moduledoc """
  Builds a set's booster file (`priv/sets/<set>.txt`, see `Doppelgang.CardSet`) from
  MTGJSON's published data, and the oracle text of the booster's cards the engine can't
  play yet.

  A booster's sheets name cards by uuid, and a sheet can hold cards of other sets (the
  Special Guests of a Play Booster); the booster's `sourceSetCodes` say which sets, and each
  of them is fetched to name the uuids. A uuid no source set names is an error, never a
  placeholder.
  """

  alias Doppelgang.Card

  @api "https://mtgjson.com/api/v5/"
  @agent ~c"doppelgang-set-import"

  @doc "A set's MTGJSON data (`\"data\"`), fetched over the network."
  def fetch(code) do
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)
    url = String.to_charlist("#{@api}#{code}.json.gz")

    case :httpc.request(:get, {url, [{~c"user-agent", @agent}]}, [ssl: ssl_options()],
           body_format: :binary
         ) do
      {:ok, {{_, 200, _}, _, body}} ->
        body |> :zlib.gunzip() |> :json.decode() |> Map.fetch!("data")

      other ->
        raise "could not fetch #{code} from MTGJSON: #{inspect(other, limit: 3)}"
    end
  end

  defp ssl_options do
    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]
  end

  @doc """
  The set's `booster` type as `%{set: data, sets: [data]}`: the set's data and that of
  every source set of the booster (the set itself included).
  """
  def load(code, type, fetch \\ &fetch/1) do
    set = fetch.(code)
    booster = booster!(set, code, type)
    others = Enum.reject(booster["sourceSetCodes"] || [], &(&1 == code))
    %{set: set, sets: [set | Enum.map(others, fetch)]}
  end

  defp booster!(set, code, type) do
    get_in(set, ["booster", type]) ||
      raise "#{code} has no #{type} booster (it has #{inspect(Map.keys(set["booster"] || %{}))})"
  end

  @doc """
  The booster file's text. Raises if a sheet's uuid is named by none of the sets.
  """
  def booster_file(%{set: set, sets: sets}, type) do
    booster = booster!(set, set["code"], type)
    names = Map.new(for s <- sets, c <- s["cards"], do: {c["uuid"], card_name(c)})

    identities = Map.new(for s <- sets, c <- s["cards"], do: {card_name(c), identity(c)})

    variants =
      for v <- booster["boosters"] do
        contents =
          v["contents"] |> Enum.sort() |> Enum.map_join(",", fn {s, n} -> "#{s}=#{n}" end)

        "variant|#{v["weight"]}|#{contents}"
      end

    sheets =
      for {sheet, data} <- Enum.sort(booster["sheets"]) do
        entries =
          data["cards"]
          |> Enum.map(fn {uuid, weight} -> {name!(names, uuid, sheet), weight} end)
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
          |> Enum.map(fn {name, weights} -> {name, Enum.sum(weights)} end)
          |> Enum.sort()

        entries =
          if data["balanceColors"],
            do: for({name, w} <- entries, do: {name, "#{w}|#{identities[name]}"}),
            else: entries

        foil = if data["foil"], do: "foil", else: "plain"
        balance = if data["balanceColors"], do: "true", else: "false"

        ["sheet|#{sheet}|#{foil}|#{balance}" | for({n, w} <- entries, do: "card|#{n}|#{w}")]
      end

    Enum.join(["booster|#{type}" | variants] ++ List.flatten(sheets), "\n") <> "\n"
  end

  # A card's colours for a sheet that balances them: its colour identity, but none for a land.
  defp identity(card) do
    if "Land" in card["types"], do: "", else: Enum.join(card["colorIdentity"] || [])
  end

  # A double-faced card is known by its front face, as in `priv/cards.txt`.
  defp card_name(%{"layout" => layout} = card) when layout in ["transform", "modal_dfc"],
    do: card["name"] |> String.split(" // ") |> hd()

  defp card_name(card), do: card["name"]

  defp name!(names, uuid, sheet) do
    Map.get(names, uuid) ||
      raise "sheet #{sheet}: card #{uuid} is in none of the booster's source sets"
  end

  @doc """
  The oracle text, laid out like `priv/cards.txt`, of the booster's cards the engine can't
  play yet (`known?` says whether it can), faces of one card joined by a `//` line.
  """
  def text_file(%{set: set, sets: sets}, type, known? \\ &known?/1) do
    booster = booster!(set, set["code"], type)
    by_uuid = Map.new(for s <- sets, c <- s["cards"], do: {c["uuid"], c})

    wanted =
      for {_, data} <- booster["sheets"], uuid <- Map.keys(data["cards"]), uniq: true do
        Map.fetch!(by_uuid, uuid)
      end

    wanted
    |> Enum.reject(&known?.(card_name(&1)))
    |> Enum.uniq_by(&card_name/1)
    |> Enum.sort_by(&card_name/1)
    |> Enum.map_join("\n", fn card -> block(card, by_uuid) <> "\n" end)
  end

  defp known?(name), do: Card.card?(name)

  defp block(card, by_uuid) do
    faces = [card | for(id <- card["otherFaceIds"] || [], do: Map.fetch!(by_uuid, id))]
    Enum.map_join(faces, "\n//\n", &face/1)
  end

  defp face(card) do
    cost = if card["manaCost"] in [nil, ""], do: "", else: " " <> card["manaCost"]

    stats =
      if card["power"] && card["toughness"],
        do: " #{card["power"]}/#{card["toughness"]}",
        else: ""

    Enum.join(
      Enum.reject(
        ["#{card["faceName"] || card["name"]}#{cost}", "#{card["type"]}#{stats}", card["text"]],
        &(&1 in [nil, ""])
      ),
      "\n"
    )
  end
end
