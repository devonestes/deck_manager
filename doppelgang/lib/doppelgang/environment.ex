defmodule Doppelgang.Environment do
  @moduledoc """
  Where a draft happens: a cube (`Doppelgang.Cube`, packs cut from one copy of each card)
  or a retail set (`Doppelgang.CardSet`, boosters as collated). Both give `Draft.run/2` its
  source (`source/1`), the bots their card ratings (`values/2`) and a name to show.
  """

  alias Doppelgang.{CardModel, CardSet, Cube, Rating}

  @sets %{
    ecl: %{title: "Lorwyn Eclipsed", file: Path.expand("../../priv/sets/ecl.txt", __DIR__)},
    fdn: %{title: "Foundations", file: Path.expand("../../priv/sets/fdn.txt", __DIR__)},
    fin: %{title: "Final Fantasy", file: Path.expand("../../priv/sets/fin.txt", __DIR__)},
    msh: %{
      title: "Marvel Super Heroes",
      file: Path.expand("../../priv/sets/msh.txt", __DIR__)
    },
    fra: %{title: "Reality Fracture", file: Path.expand("../../priv/sets/fra.txt", __DIR__)},
    hob: %{title: "The Hobbit", file: Path.expand("../../priv/sets/hob.txt", __DIR__)},
    sos: %{
      title: "Secrets of Strixhaven",
      file: Path.expand("../../priv/sets/sos.txt", __DIR__)
    },
    mh3: %{
      title: "Modern Horizons 3",
      file: Path.expand("../../priv/sets/mh3.txt", __DIR__)
    },
    mkm: %{
      title: "Murders at Karlov Manor",
      file: Path.expand("../../priv/sets/mkm.txt", __DIR__)
    },
    neo: %{
      title: "Kamigawa: Neon Dynasty",
      file: Path.expand("../../priv/sets/neo.txt", __DIR__)
    },
    dft: %{
      title: "Aetherdrift",
      file: Path.expand("../../priv/sets/dft.txt", __DIR__)
    },
    blb: %{
      title: "Bloomburrow",
      file: Path.expand("../../priv/sets/blb.txt", __DIR__)
    },
    dsk: %{
      title: "Duskmourn: House of Horror",
      file: Path.expand("../../priv/sets/dsk.txt", __DIR__)
    },
    eoe: %{
      title: "Edge of Eternities",
      file: Path.expand("../../priv/sets/eoe.txt", __DIR__)
    },
    lci: %{
      title: "The Lost Caverns of Ixalan",
      file: Path.expand("../../priv/sets/lci.txt", __DIR__)
    },
    otj: %{
      title: "Outlaws of Thunder Junction",
      file: Path.expand("../../priv/sets/otj.txt", __DIR__)
    },
    spm: %{
      title: "Marvel's Spider-Man",
      file: Path.expand("../../priv/sets/spm.txt", __DIR__)
    },
    tdm: %{
      title: "Tarkir: Dragonstorm",
      file: Path.expand("../../priv/sets/tdm.txt", __DIR__)
    },
    tla: %{
      title: "Avatar: The Last Airbender",
      file: Path.expand("../../priv/sets/tla.txt", __DIR__)
    },
    tmt: %{
      title: "Teenage Mutant Ninja Turtles",
      file: Path.expand("../../priv/sets/tmt.txt", __DIR__)
    },
    trk: %{title: "Star Trek", file: Path.expand("../../priv/sets/trk.txt", __DIR__)},
    woe: %{
      title: "Wilds of Eldraine",
      file: Path.expand("../../priv/sets/woe.txt", __DIR__)
    }
  }

  for {_, %{file: file}} <- @sets, do: @external_resource(file)

  @parsed Map.new(@sets, fn {id, %{file: file}} ->
            {id, file |> File.read!() |> CardSet.parse()}
          end)

  @network_scale 5.0

  @doc "Rating points per unit of log-odds of a card-value network, for `CardModel.values/3`."
  def network_scale, do: @network_scale

  @doc "Every environment: the cubes (pauper first), then the sets."
  def all, do: Enum.sort_by(Cube.cubes(), &(&1 != :pauper)) ++ Enum.sort(Map.keys(@sets))

  @doc "`:cube` or `:set`."
  def kind(env), do: if(Map.has_key?(@sets, env), do: :set, else: :cube)

  @doc "The name to show a player."
  def title(env) do
    case @sets do
      %{^env => %{title: title}} -> title
      _ -> Cube.title(env)
    end
  end

  @doc "The other versions of an environment's list (`Cube.other_versions/1`); a set has none."
  def other_versions(env), do: Cube.other_versions(env)

  @doc "The environment named `name` (a string): `{:ok, env}` or `:error`."
  def parse(name) when is_binary(name) do
    case Enum.find(all(), &(Atom.to_string(&1) == name)) do
      nil -> :error
      env -> {:ok, env}
    end
  end

  @doc "As `parse/1`, raising for an unknown name."
  def parse!(name) do
    case parse(name) do
      {:ok, env} ->
        env

      :error ->
        raise ArgumentError,
              "no environment #{inspect(name)}; they are #{Enum.map_join(all(), ", ", &Atom.to_string/1)}"
    end
  end

  @doc "The set `id`, keeping only the cards the engine can play (`CardSet.load/4`)."
  def set(id) do
    CardSet.load(id, @sets[id].title, Map.fetch!(@parsed, id))
  end

  @doc "How many cards the engine can play, and how many the environment has."
  def ready(env) do
    case kind(env) do
      :set ->
        s = set(env)
        {s.total - s.skipped, s.total}

      :cube ->
        {length(Cube.cards(env)), length(Cube.names(env))}
    end
  end

  @doc """
  What `Doppelgang.Draft.run/2` drafts from: a cube's playable cards, repeated to fill the
  packs (`Cube.pool/1`), or the `CardSet`.
  """
  def source(env) do
    case kind(env) do
      :set -> set(env)
      :cube -> Cube.pool(env)
    end
  end

  @doc "The cards a draft of `source` (`source/1`) uses (a set's once each)."
  def cards(%CardSet{} = set), do: CardSet.cards(set)
  def cards(cards) when is_list(cards), do: cards

  @doc """
  The bots' ratings of `cards` in `env`, the same way for every cube and set: the card-value
  network (`CardModel.saved/1`: the environment's fine-tuned model, else the base model without
  its per-card offsets). `Rating.values/1` (the old hand-written ratings with per-card
  corrections) only stands in when no model is saved at all.
  """
  def values(env, cards) do
    cards = Enum.uniq_by(cards, & &1.name)

    case network(env) do
      nil -> Rating.values(cards)
      model -> CardModel.values(model, cards, scale: @network_scale)
    end
  end

  defp network(env) do
    cond do
      model = CardModel.saved(Atom.to_string(env)) ->
        tuned = Path.join([:code.priv_dir(:doppelgang), "card_models", "#{env}.etf"])
        if File.exists?(tuned), do: model, else: Map.delete(model, :offsets)

      true ->
        nil
    end
  end
end
