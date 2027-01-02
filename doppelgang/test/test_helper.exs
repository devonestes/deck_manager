# Tests that train networks or play whole drafts are tagged `:slow`: `mix test.all` runs them too.
# What the networks think of a position is tagged `:opinion`: asked after a training, not a fault of the code.
# A test outside any game is guarded too: past its limit the watchdog stops the run instead of the machine swapping.
Doppelgang.MemoryWatchdog.ensure_started()
# They run beside a training run as well, when a minute isn't enough for some.
ExUnit.start(exclude: [:slow, :opinion], timeout: 300_000)
