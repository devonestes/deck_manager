# Tests that train networks or play whole drafts are tagged `:slow`: `mix test.all` runs them too.
# They run beside a training run as well, when a minute isn't enough for some.
ExUnit.start(exclude: [:slow], timeout: 300_000)
