# Tests that train networks or play whole drafts are tagged `:slow`: `mix test.all` runs them too.
ExUnit.start(exclude: [:slow])
