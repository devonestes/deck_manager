defmodule Mix.Tasks.Compile.DoppelgangNative do
  @moduledoc false
  # Builds the networks' arithmetic (`c_src/net.c`, `Doppelgang.Native`). Without a C compiler the project works as well,
  # only slowly.
  use Mix.Task.Compiler

  @source "c_src/net.c"

  @impl true
  def run(_args) do
    source = Path.expand(@source, __DIR__)
    dir = Path.join(Mix.Project.app_path(), "native")
    # What it was built from, to know when to build it again.
    {made, mark} = {Path.join(dir, "net.so"), Path.join(dir, "net.md5")}
    sum = source |> File.read!() |> :erlang.md5() |> Base.encode16()

    if File.exists?(made) and File.read(mark) == {:ok, sum} do
      {:noop, []}
    else
      File.mkdir_p!(dir)
      # Under another name first: a library that is in use must not be written into.
      new = Path.join(dir, "net-#{System.pid()}.so")

      case build(source, new) do
        :ok ->
          File.rename!(new, made)
          File.write!(mark, sum)
          {:ok, []}

        {:error, why} ->
          File.rm(new)
          File.rm(made)

          Mix.shell().error(
            "#{@source} could not be built, networks are worked out in Elixir, slowly: #{why}"
          )

          {:noop, []}
      end
    end
  end

  defp build(source, to) do
    include = Path.join([to_string(:code.root_dir()), "usr", "include"])

    # The fastest matrix products there are: Apple's; elsewhere OpenBLAS, else the compiler's own loops for this processor.
    ways =
      case :os.type() do
        {:unix, :darwin} ->
          [~w(-undefined dynamic_lookup -framework Accelerate)]

        _ ->
          [
            ~w(-DOPENBLAS -I/usr/include/openblas -march=native -lopenblas -lm),
            ~w(-march=native -lm),
            ~w(-lm)
          ]
      end

    # Its own arithmetic may be reordered, but what isn't a number must still be seen.
    args =
      ~w(-O3 -ffast-math -fno-finite-math-only -fPIC -shared -I#{include} -o #{to} #{source})

    case System.find_executable(System.get_env("CC", "cc")) do
      nil ->
        {:error, "no C compiler"}

      cc ->
        Enum.reduce_while(ways, nil, fn way, _ ->
          case System.cmd(cc, args ++ way, stderr_to_stdout: true) do
            {_, 0} -> {:halt, :ok}
            {said, _} -> {:cont, {:error, said}}
          end
        end)
    end
  end
end

defmodule Doppelgang.MixProject do
  use Mix.Project

  def project do
    [
      app: :doppelgang,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      # Before the modules, which load it when they are.
      compilers: [:doppelgang_native] ++ Mix.compilers(),
      aliases: ["test.all": &test_all/1]
    ]
  end

  def cli, do: [preferred_envs: ["test.all": :test]]

  # The slow tests load many networks at once: `Doppelgang.Roomy` (not compiled yet when this file is read).
  defp test_all(args) do
    {_, status} =
      System.cmd("mix", ["test", "--include", "slow" | args],
        env: [{"ELIXIR_ERL_OPTIONS", "+MIscs 8192"}, {"MIX_ENV", "test"}],
        into: IO.stream(),
        stderr_to_stdout: true
      )

    if status != 0, do: exit({:shutdown, status})
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      # Fitting the value model (`Doppelgang.Value`); EXLA compiles it for the CPU.
      {:nx, "~> 0.9"},
      {:exla, "~> 0.9"},
      # EXLA 0.13.1 builds against fine 0.1, not 0.2.
      {:fine, "~> 0.1.6", override: true, runtime: false}
    ]
  end
end
