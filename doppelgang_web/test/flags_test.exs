defmodule DoppelgangWeb.FlagsTest do
  use ExUnit.Case, async: true

  alias DoppelgangWeb.Flags

  test "a move flagged with an older engine is asked again, by the bot of its cube" do
    flags = Map.new(Flags.all(), fn {file, flag} -> {String.slice(file, 0, 15), flag} end)
    assert Flags.env(flags["20261220T152918"]) == :pauper
    assert Flags.env(flags["20261220T130735"]) == :on_a_stick
    assert is_binary(Flags.replay(flags["20261220T152918"]))
  end
end
