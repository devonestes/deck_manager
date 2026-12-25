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
      | if(Application.get_env(:doppelgang_web, DoppelgangWeb.Endpoint)[:server],
          do: [{Task, &DoppelgangWeb.DraftSession.warm/0}],
          else: []
        )
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: DoppelgangWeb.Supervisor)
  end
end
