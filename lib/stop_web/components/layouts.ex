defmodule StopWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use StopWeb, :html

  embed_templates "layouts/*"

  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="game-navbar sticky top-0 z-30 px-4 sm:px-6">
      <div class="mx-auto max-w-4xl h-15 flex items-center justify-between gap-3">
        <.link
          navigate={~p"/"}
          class="group inline-flex items-center gap-2.5 focus:outline-none"
        >
          <span class="relative inline-flex items-center justify-center size-9 shrink-0">
            <svg
              viewBox="0 0 64 64"
              class="size-9 drop-shadow-[0_2px_0_rgba(29,26,44,0.85)] group-hover:-rotate-6 transition-transform"
              aria-hidden="true"
            >
              <polygon
                points="20,4 44,4 60,20 60,44 44,60 20,60 4,44 4,20"
                fill="#E63946"
                stroke="#1D1A2C"
                stroke-width="4.5"
                stroke-linejoin="round"
              />
              <text
                x="32"
                y="40"
                text-anchor="middle"
                font-family="Fredoka, system-ui, sans-serif"
                font-weight="700"
                font-size="25"
                fill="#FFFDF7"
              >
                S!
              </text>
            </svg>
          </span>
          <div class="leading-none">
            <div class="font-display text-xl font-bold tracking-tight">STOP!</div>
            <div class="text-[11px] font-bold text-[var(--game-muted)] tracking-wide">
              Alto el lápiz
            </div>
          </div>
        </.link>

        <.theme_toggle />
      </div>
    </header>

    <main class="px-4 py-6 sm:px-6">
      <div class="mx-auto max-w-4xl">
        {render_slot(@inner_block)}
      </div>
    </main>

    <.flash_group flash={@flash} />
    """
  end

  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={gettext("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={gettext("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end

  def theme_toggle(assigns) do
    ~H"""
    <div
      class="relative inline-flex flex-row items-center rounded-full border-2 border-[var(--game-border)] bg-[var(--game-surface-alt)] p-0.5"
      aria-label="Theme"
    >
      <div class="absolute w-1/3 h-[calc(100%-4px)] top-0.5 rounded-full bg-[var(--game-surface)] border border-[var(--game-border)] left-0.5 [[data-theme=light]_&]:left-[33.33%] [[data-theme=dark]_&]:left-[65%] [[data-theme-source=system]_&]:!left-0.5 transition-[left]" />

      <button
        type="button"
        title="System"
        class="relative z-1 flex p-1.5 cursor-pointer w-8 justify-center"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="system"
      >
        <.icon name="hero-computer-desktop-micro" class="size-4 opacity-80 hover:opacity-100" />
      </button>

      <button
        type="button"
        title="Light"
        class="relative z-1 flex p-1.5 cursor-pointer w-8 justify-center"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-80 hover:opacity-100" />
      </button>

      <button
        type="button"
        title="Dark"
        class="relative z-1 flex p-1.5 cursor-pointer w-8 justify-center"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-80 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
