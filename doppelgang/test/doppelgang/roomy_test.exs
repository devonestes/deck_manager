defmodule Doppelgang.RoomyTest do
  use ExUnit.Case, async: false

  alias Doppelgang.Roomy

  test "a task runs here when there is room" do
    was = System.get_env("ELIXIR_ERL_OPTIONS")

    on_exit(fn ->
      if was,
        do: System.put_env("ELIXIR_ERL_OPTIONS", was),
        else: System.delete_env("ELIXIR_ERL_OPTIONS")
    end)

    System.put_env("ELIXIR_ERL_OPTIONS", Roomy.options())
    assert Roomy.roomy?()
    assert Roomy.run(["never"], fn -> :here end) == :here
    System.delete_env("ELIXIR_ERL_OPTIONS")
    refute Roomy.roomy?()
  end
end
