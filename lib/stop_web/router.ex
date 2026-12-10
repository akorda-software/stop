defmodule StopWeb.Router do
  use StopWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {StopWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", StopWeb do
    pipe_through :browser

    live_session :stop_game, on_mount: StopWeb.PlayerHook do
      live "/", HomeLive, :index
      live "/sala/:code", RoomLive, :show
    end
  end

  if Application.compile_env(:stop, :dev_routes) do
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: StopWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end
end
