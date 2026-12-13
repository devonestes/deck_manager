defmodule DeckManager.Sim.Forge do
  @moduledoc """
  Plays built decks against each other with Forge's AI, headless.

  Forge (https://github.com/Card-Forge/forge) is a Java rules engine with AI
  players. Its `sim` mode runs AI-vs-AI games from the command line; we use its
  round-robin tournament so all of a draft's decks play each other inside one
  JVM, paying the ~15s startup once instead of per game.

  The JVM is kept polite so it can run while you work: low priority via
  `taskpolicy -b` (macOS background QoS: efficiency cores, yields to you), a
  1 GB heap cap, the serial GC, and `ActiveProcessorCount=1` so it doesn't
  spin up a thread per core.

  Configure with `FORGE_HOME` (default `~/sandbox/forge`) and `FORGE_JAVA`
  (default Homebrew's openjdk@21, then `java` on the PATH).
  """

  alias DeckManager.Sim.Cube

  @doc """
  Write `decks` (`[{name, deck}]`) to a temp dir and play a round robin.
  Returns `{:ok, games}`, `{:error, :interrupted}` if Forge was killed, or
  `{:error, reason}`; see `parse/1` for `games`.

  Options: `:match` (best-of, default 1), `:clock` (seconds before a game is
  called a draw, default 180), `:ai` (AI profile for every player, e.g.
  `"Hardest"`; see `profile_home/1`), `:monte_carlo` (`"on"`, `"max"` or
  `"off"`: Forge's flat Monte Carlo search, off in sims by default),
  `:background` (default true: run at macOS
  background priority, efficiency cores only; false for unattended runs that
  may use the whole machine).
  """
  def round_robin(decks, opts \\ []) do
    # unique_integer restarts with each VM, so a dir left behind by a killed
    # run could be reused and Forge would play its stale decks too.
    id = "#{System.pid()}_#{System.unique_integer([:positive])}"
    dir = Path.join(System.tmp_dir!(), "deck_sim_#{id}")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)

    try do
      Enum.each(decks, fn {name, deck} ->
        File.write!(Path.join(dir, "#{name}.dck"), dck(name, deck))
      end)

      args =
        java_args() ++
          ["sim", "-D", dir, "-t", "RoundRobin", "-p", "2", "-q"] ++
          ["-m", to_string(Keyword.get(opts, :match, 1))] ++
          ["-c", to_string(Keyword.get(opts, :clock, 180))] ++
          if(opts[:monte_carlo], do: ["-mc", opts[:monte_carlo]], else: [])

      cwd = if opts[:ai], do: profile_home(opts[:ai]), else: home()

      {cmd, argv} =
        if Keyword.get(opts, :background, true),
          do: {"taskpolicy", ["-b", java() | args]},
          else: {java(), args}

      case System.cmd(cmd, argv, cd: cwd, stderr_to_stdout: true) do
        {out, 0} -> {:ok, parse(out)}
        # Killed by a signal (Ctrl-C, stopping the run): not a real result.
        {_out, code} when code in [130, 137, 143] -> {:error, :interrupted}
        {out, code} -> {:error, "forge exited #{code}: #{out |> String.slice(-2000..-1//1)}"}
      end
    after
      File.rm_rf!(dir)
    end
  end

  @doc "A built deck as a Forge `.dck` file."
  def dck(name, %{spells: spells, lands: lands, basics: basics}) do
    cards =
      (spells ++ lands)
      |> Enum.frequencies_by(&Cube.forge_name/1)
      |> Enum.concat(basics)
      |> Enum.map(fn {card, n} -> "#{n} #{card}" end)

    Enum.join(["[metadata]", "Name=#{name}", "[Main]" | cards], "\n") <> "\n"
  end

  @doc """
  Parse Forge's tournament output into
  `[%{a: name, b: name, winner: name | nil, turns: n | nil}]`, one per game.
  `winner: nil` is a draw (usually the clock running out).
  """
  def parse(output) do
    output
    |> String.split("\n")
    |> Enum.reduce({nil, []}, &parse_line/2)
    |> then(fn {current, games} -> close(current, games) end)
    |> Enum.reverse()
  end

  @round ~r/^Round \d+ - (\S+)\[\d+\] vs (\S+)\[\d+\]/
  @won ~r/^Game Result: Game \d+ ended in \d+ ms\. (\S+) has won!/
  @drawn ~r/^Game Result: Game \d+ ended in .*[Dd]raw/
  @turn ~r/^Game Outcome: Turn (\d+)/

  defp parse_line(line, {current, games}) do
    line = String.trim(line)

    cond do
      match = Regex.run(@round, line) ->
        [_, a, b] = match
        {%{a: a, b: b, results: [], turns: nil}, close(current, games)}

      current == nil ->
        {current, games}

      match = Regex.run(@turn, line) ->
        [_, turns] = match
        {%{current | turns: String.to_integer(turns)}, games}

      match = Regex.run(@won, line) ->
        [_, winner] = match
        {%{current | results: [{winner, current.turns} | current.results], turns: nil}, games}

      Regex.match?(@drawn, line) ->
        {%{current | results: [{nil, current.turns} | current.results], turns: nil}, games}

      String.starts_with?(line, "End Round") ->
        {nil, close(current, games)}

      true ->
        {current, games}
    end
  end

  # A match with no game result at all (e.g. the clock ran out before Forge
  # printed one) counts as a single drawn game.
  defp close(nil, games), do: games

  defp close(%{a: a, b: b, results: []}, games),
    do: [%{a: a, b: b, winner: nil, turns: nil} | games]

  defp close(%{a: a, b: b, results: results}, games) do
    results
    |> Enum.reverse()
    |> Enum.map(fn {winner, turns} -> %{a: a, b: b, winner: winner, turns: turns} end)
    |> Enum.reverse()
    |> Enum.concat(games)
  end

  defp java_args do
    [
      "-Xmx1g",
      "-XX:+UseSerialGC",
      "-XX:ActiveProcessorCount=1",
      "-Djava.awt.headless=true",
      "-Dio.netty.tryReflectionSetAccessible=true",
      "-Dfile.encoding=UTF-8",
      "-jar",
      jar()
    ]
  end

  @doc "Forge's install dir."
  def home, do: System.get_env("FORGE_HOME") || Path.expand("~/sandbox/forge")

  @doc """
  A Forge home where `profile` is the AI everyone plays with. Forge's sim
  tournaments ignore `-a` and always load `res/ai/Default.ai` from the
  working directory, so this is a sibling of `home/0` (`forge-profiles/<name>`)
  that symlinks everything except `res/ai`, whose `Default.ai` is a copy of
  `<profile>.ai`. Built on first use.
  """
  def profile_home(profile) do
    src = Path.join(home(), "res/ai/#{profile}.ai")
    unless File.exists?(src), do: raise("No Forge AI profile #{src}")
    dir = Path.join([Path.dirname(home()), "forge-profiles", profile])
    ai = Path.join(dir, "res/ai")

    unless File.exists?(Path.join(ai, "Default.ai")) do
      File.rm_rf!(dir)
      File.mkdir_p!(ai)
      File.ln_s!(jar(), Path.join(dir, Path.basename(jar())))

      for entry <- File.ls!(Path.join(home(), "res")), entry != "ai" do
        File.ln_s!(Path.join([home(), "res", entry]), Path.join([dir, "res", entry]))
      end

      for file <- File.ls!(Path.join(home(), "res/ai")) do
        File.cp!(Path.join([home(), "res/ai", file]), Path.join(ai, file))
      end

      File.cp!(src, Path.join(ai, "Default.ai"))
    end

    dir
  end

  defp jar do
    case Path.wildcard(Path.join(home(), "forge-gui-desktop-*-jar-with-dependencies.jar")) do
      [jar | _] -> jar
      [] -> raise "No Forge desktop jar in #{home()}; set FORGE_HOME"
    end
  end

  defp java do
    System.get_env("FORGE_JAVA") ||
      Enum.find(["/opt/homebrew/opt/openjdk@21/bin/java"], &File.exists?/1) ||
      System.find_executable("java") ||
      raise "No Java found; brew install openjdk@21 or set FORGE_JAVA"
  end

  @doc "Card names (front faces) Forge has scripts for, to catch unsupported cards early."
  def known_names do
    zip = Path.join(home(), "res/cardsfolder/cardsfolder.zip") |> String.to_charlist()
    {:ok, files} = :zip.extract(zip, [:memory])

    # Split cards (and Rooms) define each half with its own Name: line; deck
    # files name them "A // B".
    files
    |> Enum.flat_map(fn {_, body} ->
      names = ~r/^Name:(.+?)\r?$/m |> Regex.scan(body, capture: :all_but_first) |> Enum.map(&hd/1)

      if body =~ ~r/^AlternateMode:Split\r?$/m and length(names) == 2,
        do: [Enum.join(names, " // ") | names],
        else: names
    end)
    |> MapSet.new()
  end
end
