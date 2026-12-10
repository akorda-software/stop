defmodule Stop.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      StopWeb.Telemetry,
      {DNSCluster, query: Application.get_env(:stop, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Stop.PubSub},
      {Registry, keys: :unique, name: Stop.Games.Registry},
      {DynamicSupervisor, name: Stop.Games.Supervisor, strategy: :one_for_one},
      Stop.Games.Dictionary,
      Stop.Games.Matchmaking,
      # Start to serve requests, typically the last entry
      StopWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Stop.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    StopWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
