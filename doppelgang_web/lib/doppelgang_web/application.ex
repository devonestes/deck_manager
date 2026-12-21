defmodule DoppelgangWeb.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_type, _args) do
    Doppelgang.MemoryWatchdog.ensure_started()

    children = [
      {Phoenix.PubSub, name: DoppelgangWeb.PubSub},
      DoppelgangWeb.Store,
      DoppelgangWeb.Endpoint
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: DoppelgangWeb.Supervisor)
  end
end
