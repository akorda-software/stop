defmodule StopWeb.HomeLive do
  use StopWeb, :live_view

  alias Phoenix.PubSub
  alias Stop.Games.{Category, Manager, Matchmaking}
  alias StopWeb.PlayerHook

  @impl true
  def mount(_params, _session, socket) do
    locale = socket.assigns[:locale] || "es"
    player_id = socket.assigns.player_id

    {waiting_in_locale, rejoin_room, clear_last_room?} =
      if connected?(socket) do
        PubSub.subscribe(Stop.PubSub, Matchmaking.player_topic(player_id))
        PubSub.subscribe(Stop.PubSub, Matchmaking.queue_topic(locale))
        waiting = Matchmaking.status(locale).waiting

        case find_rejoinable_room(socket.assigns[:last_room], player_id) do
          {:ok, info} -> {waiting, info, false}
          :clear -> {waiting, nil, true}
          :none -> {waiting, nil, false}
        end
      else
        {0, nil, false}
      end

    socket =
      socket
      |> assign(:page_title, page_title(locale))
      |> assign(:nickname, socket.assigns[:nickname] || "")
      |> assign(:locale, locale)
      |> assign(:join_code, "")
      |> assign(:selected, Category.classic())
      |> assign(:max_rounds, 5)
      |> assign(:round_seconds, 60)
      |> assign(:queue_status, nil)
      |> assign(:waiting_count, waiting_in_locale)
      |> assign(:rejoin_room, rejoin_room)
      |> assign(:error, nil)

    socket =
      if clear_last_room?,
        do: push_event(socket, "persist_player", %{last_room: ""}),
        else: socket

    {:ok, socket}
  end

  @impl true
  def handle_event("noop", _params, socket), do: {:noreply, socket}

  def handle_event("dismiss_rejoin", _params, socket) do
    {:noreply,
     socket
     |> assign(:rejoin_room, nil)
     |> push_event("persist_player", %{last_room: ""})}
  end

  def handle_event("update_nick", %{"nickname" => nick}, socket) do
    nick = nick |> to_string() |> String.slice(0, 20)

    {:noreply,
     socket
     |> assign(:nickname, nick)
     |> assign(:error, nil)
     |> push_event("persist_player", %{nickname: nick})}
  end

  def handle_event("cycle_avatar", _params, socket) do
    avatars = PlayerHook.avatars()
    idx = Enum.find_index(avatars, &(&1 == socket.assigns.avatar)) || 0
    next = Enum.at(avatars, rem(idx + 1, length(avatars)))

    {:noreply,
     socket
     |> assign(:avatar, next)
     |> push_event("persist_player", %{avatar: next})}
  end

  def handle_event("set_locale", %{"locale" => loc}, socket) when loc in ["es", "en"] do
    old_loc = socket.assigns.locale

    if socket.assigns.queue_status do
      Matchmaking.leave(old_loc, socket.assigns.player_id)
    end

    waiting_count =
      if connected?(socket) and old_loc != loc do
        PubSub.unsubscribe(Stop.PubSub, Matchmaking.queue_topic(old_loc))
        PubSub.subscribe(Stop.PubSub, Matchmaking.queue_topic(loc))
        Matchmaking.status(loc).waiting
      else
        socket.assigns.waiting_count
      end

    Gettext.put_locale(StopWeb.Gettext, loc)

    {:noreply,
     socket
     |> assign(:locale, loc)
     |> assign(:page_title, page_title(loc))
     |> assign(:queue_status, nil)
     |> assign(:waiting_count, waiting_count)
     |> assign(:error, nil)
     |> push_event("persist_player", %{locale: loc})}
  end

  def handle_event("toggle_category", %{"id" => id}, socket) do
    selected =
      if id in socket.assigns.selected do
        List.delete(socket.assigns.selected, id)
      else
        if length(socket.assigns.selected) < 12,
          do: socket.assigns.selected ++ [id],
          else: socket.assigns.selected
      end

    {:noreply, socket |> assign(:selected, selected) |> assign(:error, nil)}
  end

  def handle_event("preset_categories", %{"preset" => "classic"}, socket) do
    {:noreply, socket |> assign(:selected, Category.classic()) |> assign(:error, nil)}
  end

  def handle_event("preset_categories", %{"preset" => "clear"}, socket) do
    {:noreply, socket |> assign(:selected, []) |> assign(:error, nil)}
  end

  def handle_event("random_categories", _, socket) do
    {:noreply, socket |> assign(:selected, Category.random(10)) |> assign(:error, nil)}
  end

  def handle_event("update_opts", params, socket) do
    max_rounds = params["max_rounds"] |> to_int(socket.assigns.max_rounds, 1, 10)
    round_seconds = params["round_seconds"] |> to_int(socket.assigns.round_seconds, 20, 180)
    {:noreply, socket |> assign(:max_rounds, max_rounds) |> assign(:round_seconds, round_seconds)}
  end

  def handle_event("update_join_code", %{"code" => code}, socket) do
    clean =
      code
      |> to_string()
      |> String.upcase()
      |> String.replace(~r/[^A-Z]/, "")
      |> String.slice(0, 6)

    {:noreply, socket |> assign(:join_code, clean) |> assign(:error, nil)}
  end

  def handle_event("create_room", _, socket) do
    nick = String.trim(socket.assigns.nickname || "")

    cond do
      nick == "" ->
        {:noreply, assign(socket, :error, t(socket, :need_name))}

      length(socket.assigns.selected) < 3 ->
        {:noreply, assign(socket, :error, t(socket, :need_categories))}

      true ->
        case Manager.create_friends(
               locale: socket.assigns.locale,
               categories: socket.assigns.selected,
               max_rounds: socket.assigns.max_rounds,
               round_seconds: socket.assigns.round_seconds,
               host_id: socket.assigns.player_id
             ) do
          {:ok, code} ->
            Manager.join(code, socket.assigns.player_id, nick, socket.assigns.avatar)

            {:noreply,
             socket
             |> push_event("persist_player", %{
               nickname: nick,
               avatar: socket.assigns.avatar,
               locale: socket.assigns.locale
             })
             |> push_navigate(to: ~p"/sala/#{code}")}

          {:error, _} ->
            {:noreply, assign(socket, :error, t(socket, :need_categories))}
        end
    end
  end

  def handle_event("join_room", %{"code" => code}, socket) do
    nick = String.trim(socket.assigns.nickname || "")
    code = Manager.normalize_code(code)

    cond do
      nick == "" ->
        {:noreply, assign(socket, :error, t(socket, :need_name))}

      code == "" ->
        {:noreply, assign(socket, :error, t(socket, :enter_code))}

      true ->
        case Manager.get(code) do
          {:ok, _} ->
            case Manager.join(code, socket.assigns.player_id, nick, socket.assigns.avatar) do
              {:ok, _} ->
                {:noreply,
                 socket
                 |> push_event("persist_player", %{
                   nickname: nick,
                   avatar: socket.assigns.avatar,
                   locale: socket.assigns.locale
                 })
                 |> push_navigate(to: ~p"/sala/#{code}")}

              {:error, :room_full} ->
                {:noreply, assign(socket, :error, t(socket, :room_full))}

              {:error, _} ->
                {:noreply, assign(socket, :error, t(socket, :room_not_found))}
            end

          {:error, _} ->
            {:noreply, assign(socket, :error, t(socket, :room_not_found))}
        end
    end
  end

  def handle_event("quick_play", _, socket) do
    nick = String.trim(socket.assigns.nickname || "")

    if nick == "" do
      {:noreply, assign(socket, :error, t(socket, :need_name))}
    else
      socket =
        push_event(socket, "persist_player", %{
          nickname: nick,
          avatar: socket.assigns.avatar,
          locale: socket.assigns.locale
        })

      case Matchmaking.enqueue(
             socket.assigns.locale,
             socket.assigns.player_id,
             nick,
             socket.assigns.avatar,
             self()
           ) do
        {:matched, code} ->
          {:noreply, push_navigate(socket, to: ~p"/sala/#{code}")}

        {:waiting, n} ->
          {:noreply, socket |> assign(:queue_status, %{waiting: n}) |> assign(:error, nil)}
      end
    end
  end

  def handle_event("leave_queue", _, socket) do
    Matchmaking.leave(socket.assigns.locale, socket.assigns.player_id)
    {:noreply, assign(socket, :queue_status, nil)}
  end

  @impl true
  def handle_info({:match_found, code}, socket) do
    {:noreply, socket |> assign(:queue_status, nil) |> push_navigate(to: ~p"/sala/#{code}")}
  end

  def handle_info({:queue_updated, count}, socket) do
    socket = assign(socket, :waiting_count, count)

    socket =
      if socket.assigns.queue_status do
        assign(socket, :queue_status, %{waiting: max(count, 1)})
      else
        socket
      end

    {:noreply, socket}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  defp to_int(nil, d, _, _), do: d

  defp to_int(v, d, min, max) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n |> max(min) |> min(max)
      :error -> d
    end
  end

  defp to_int(v, _, min, max) when is_integer(v), do: v |> max(min) |> min(max)

  defp page_title("en"), do: "STOP! · Categories word game"
  defp page_title(_), do: "STOP! · Alto el lápiz"

  defp t(socket, key) do
    en? = socket.assigns.locale == "en"

    case key do
      :need_name ->
        if en?, do: "Enter your name first", else: "Escribe tu nombre primero"

      :need_categories ->
        if en?, do: "Pick at least 3 categories", else: "Elige al menos 3 categorías"

      :enter_code ->
        if en?, do: "Enter a 6-letter room code", else: "Escribe el código de 6 letras"

      :room_not_found ->
        if en?, do: "Room not found", else: "Sala no encontrada"

      :room_full ->
        if en?, do: "This room is full", else: "La sala está llena"
    end
  end

  defp find_rejoinable_room(nil, _player_id), do: :none
  defp find_rejoinable_room("", _player_id), do: :none

  defp find_rejoinable_room(code, player_id) do
    code = Manager.normalize_code(code)

    case Manager.get(code) do
      {:ok, %{status: status, players: players}} when status != :finished ->
        case Enum.find(players, &(&1.id == player_id)) do
          nil -> :clear
          me -> {:ok, %{code: code, status: status, nickname: me.nickname, avatar: me.avatar}}
        end

      _ ->
        :clear
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div id="home-root" phx-hook="LocalPlayer" class="max-w-3xl mx-auto space-y-6 pb-16">
        <%!-- Tabletop Hero with physical letter tiles --%>
        <section class="pt-2 pb-1 flex flex-col sm:flex-row sm:items-center justify-between gap-5">
          <div class="space-y-3">
            <div class="flex items-center gap-2" aria-label="STOP!">
              <span class="mini-tile mini-tile-red size-12 sm:size-14 text-3xl sm:text-4xl -rotate-3">
                S
              </span>
              <span class="mini-tile size-12 sm:size-14 text-3xl sm:text-4xl rotate-2">
                T
              </span>
              <span class="mini-tile mini-tile-gold size-12 sm:size-14 text-3xl sm:text-4xl -rotate-1">
                O
              </span>
              <span class="mini-tile mini-tile-cobalt size-12 sm:size-14 text-3xl sm:text-4xl rotate-3">
                P
              </span>
              <span class="font-display text-4xl sm:text-5xl font-bold text-[var(--game-red)] -ml-0.5 rotate-6 select-none">
                !
              </span>
            </div>

            <p class="text-base sm:text-lg font-semibold text-[var(--game-muted)] max-w-lg leading-snug">
              <%= if @locale == "en" do %>
                Fill every category starting with the round's letter and slam STOP! before everyone else.
              <% else %>
                Rellena cada categoría con la letra de la ronda y pulsa ¡STOP! antes que nadie.
              <% end %>
            </p>
          </div>

          <div
            class="inline-flex self-start sm:self-center rounded-xl border-2 border-[var(--game-border)] bg-[var(--game-surface)] p-1 gap-1 shadow-[0_3px_0_0_var(--game-shadow)]"
            role="group"
            aria-label="Language"
          >
            <button
              id="locale-es"
              type="button"
              phx-click="set_locale"
              phx-value-locale="es"
              class={[
                "font-display px-3.5 py-1.5 rounded-lg text-sm font-bold transition-colors cursor-pointer",
                if(@locale == "es",
                  do: "bg-[var(--game-cobalt)] text-white",
                  else: "text-[var(--game-muted)] hover:text-[var(--game-ink)]"
                )
              ]}
            >
              ES
            </button>
            <button
              id="locale-en"
              type="button"
              phx-click="set_locale"
              phx-value-locale="en"
              class={[
                "font-display px-3.5 py-1.5 rounded-lg text-sm font-bold transition-colors cursor-pointer",
                if(@locale == "en",
                  do: "bg-[var(--game-cobalt)] text-white",
                  else: "text-[var(--game-muted)] hover:text-[var(--game-ink)]"
                )
              ]}
            >
              EN
            </button>
          </div>
        </section>

        <%= if @rejoin_room do %>
          <div
            id="rejoin-banner"
            class="game-sheet-sm px-4 py-3.5 bg-[var(--game-surface-gold)] border-[var(--game-gold-dark)] flex flex-wrap items-center justify-between gap-3"
          >
            <div class="flex items-center gap-3 min-w-0">
              <span class="text-2xl shrink-0">{@rejoin_room.avatar}</span>
              <div class="min-w-0">
                <div class="font-display font-bold text-base leading-tight">
                  {if @locale == "en",
                    do: "Active game in room #{@rejoin_room.code}",
                    else: "Partida activa en la sala #{@rejoin_room.code}"}
                </div>
                <div class="text-xs font-semibold text-[var(--game-muted)]">
                  {if @locale == "en",
                    do: "Rejoin as #{@rejoin_room.nickname} with your score intact.",
                    else: "Vuelve a entrar como #{@rejoin_room.nickname} conservando tus puntos."}
                </div>
              </div>
            </div>

            <div class="flex items-center gap-2 shrink-0">
              <.link
                id="rejoin-btn"
                navigate={~p"/sala/#{@rejoin_room.code}"}
                class="game-btn game-btn-primary game-btn-sm"
              >
                <span>🔄</span>
                <span>{if @locale == "en", do: "Rejoin", else: "Volver a entrar"}</span>
              </.link>
              <button
                id="dismiss-rejoin-btn"
                type="button"
                phx-click="dismiss_rejoin"
                title={if @locale == "en", do: "Dismiss", else: "Cerrar"}
                class="p-1.5 rounded-lg text-[var(--game-muted)] hover:text-[var(--game-ink)] cursor-pointer"
              >
                <.icon name="hero-x-mark-mini" class="size-4" />
              </button>
            </div>
          </div>
        <% end %>

        <%= if @error do %>
          <div
            id="home-error"
            role="alert"
            class="game-sheet-sm px-4 py-3 flex items-center gap-3 bg-[var(--game-red-soft)] border-[var(--game-red)] text-[var(--game-ink)]"
          >
            <span class="size-7 rounded-full bg-[var(--game-red)] text-white inline-flex items-center justify-center shrink-0">
              <.icon name="hero-exclamation-triangle-mini" class="size-4" />
            </span>
            <span class="font-bold text-sm">{@error}</span>
          </div>
        <% end %>

        <%!-- Player Profile + Play Modes Sheet --%>
        <section class="game-sheet p-5 sm:p-6 space-y-5">
          <%!-- Player identity row --%>
          <div class="flex items-center gap-3.5">
            <button
              id="avatar-btn"
              type="button"
              phx-click="cycle_avatar"
              title={if @locale == "en", do: "Change avatar", else: "Cambiar avatar"}
              class="group relative size-15 rounded-2xl bg-[var(--game-surface-gold)] border-2 border-[var(--game-border)] shadow-[0_3px_0_0_var(--game-shadow)] flex items-center justify-center text-3xl hover:-translate-y-0.5 active:translate-y-0.5 transition-transform cursor-pointer shrink-0"
            >
              <span>{@avatar}</span>
              <span class="absolute -bottom-1.5 -right-1.5 size-6 rounded-full bg-[var(--game-surface)] border-2 border-[var(--game-border)] flex items-center justify-center text-[11px]">
                🎲
              </span>
            </button>

            <form phx-change="update_nick" phx-submit="noop" id="nick-form" class="flex-1 min-w-0">
              <label
                for="nickname-input"
                class="block text-xs font-extrabold text-[var(--game-muted)] mb-1"
              >
                {if @locale == "en",
                  do: "Your player name (tap avatar to shuffle)",
                  else: "Tu nombre en la partida (toca el avatar para cambiarlo)"}
              </label>
              <input
                id="nickname-input"
                name="nickname"
                value={@nickname}
                placeholder={if @locale == "en", do: "e.g. lightning_fox", else: "p. ej. zorro_veloz"}
                maxlength="20"
                class="game-input text-base"
                autocomplete="nickname"
              />
            </form>
          </div>

          <div class="grid sm:grid-cols-2 gap-4">
            <%!-- Quick Play Random --%>
            <div class="game-inset p-4 flex flex-col justify-between gap-4">
              <div class="space-y-1.5">
                <div class="flex items-center justify-between gap-2">
                  <h2 class="font-display text-lg font-bold flex items-center gap-2">
                    <span class="inline-flex items-center justify-center size-7 rounded-lg bg-[var(--game-gold)] border border-[var(--game-border)] text-sm">
                      ⚡
                    </span>
                    <span>{if @locale == "en", do: "Quick match", else: "Partida rápida"}</span>
                  </h2>
                  <%= if @waiting_count > 0 and is_nil(@queue_status) do %>
                    <span class="inline-flex items-center gap-1.5 px-2.5 py-0.5 rounded-full text-xs font-extrabold bg-[var(--game-emerald-soft)] text-[var(--game-emerald)] border border-[var(--game-emerald)]">
                      <span class="size-1.5 rounded-full bg-[var(--game-emerald)] animate-pulse"></span>
                      {@waiting_count} {if @locale == "en", do: "waiting", else: "esperando"}
                    </span>
                  <% end %>
                </div>
                <p class="text-sm text-[var(--game-muted)] font-medium">
                  {if @locale == "en",
                    do: "Jump into 10 random categories with 2–8 players.",
                    else: "10 categorías al azar contra 2–8 jugadores en español."}
                </p>
              </div>

              <%= if @queue_status do %>
                <div class="space-y-2.5">
                  <div class="flex items-center gap-2 text-sm font-bold text-[var(--game-cobalt)]">
                    <span class="loading loading-dots loading-sm"></span>
                    <span>
                      <%= if @locale == "en" do %>
                        Finding players ({@queue_status.waiting} in queue)…
                      <% else %>
                        Buscando rival ({@queue_status.waiting} en cola)…
                      <% end %>
                    </span>
                  </div>
                  <button
                    id="leave-queue"
                    type="button"
                    class="game-btn game-btn-paper game-btn-sm w-full"
                    phx-click="leave_queue"
                  >
                    {if @locale == "en", do: "Cancel search", else: "Salir de la cola"}
                  </button>
                </div>
              <% else %>
                <button
                  id="quick-play"
                  type="button"
                  class="game-btn game-btn-gold w-full"
                  phx-click="quick_play"
                >
                  <.icon name="hero-bolt-solid" class="size-4" />
                  <span>{if @locale == "en", do: "Play random", else: "Jugar con randoms"}</span>
                </button>
              <% end %>
            </div>

            <%!-- Join with code --%>
            <div class="game-inset p-4 flex flex-col justify-between gap-4">
              <div class="space-y-1.5">
                <h2 class="font-display text-lg font-bold flex items-center gap-2">
                  <span class="inline-flex items-center justify-center size-7 rounded-lg bg-[var(--game-surface-tint)] border border-[var(--game-border)] text-sm">
                    🎟️
                  </span>
                  <span>{if @locale == "en", do: "Join with code", else: "Unirse con código"}</span>
                </h2>
                <p class="text-sm text-[var(--game-muted)] font-medium">
                  {if @locale == "en",
                    do: "Got a 6-letter code from your friends?",
                    else: "¿Te han pasado un código de 6 letras?"}
                </p>
              </div>

              <form
                phx-change="update_join_code"
                phx-submit="join_room"
                class="flex gap-2"
                id="join-form"
              >
                <input
                  id="join-code-input"
                  name="code"
                  value={@join_code}
                  placeholder="ABCDEF"
                  maxlength="6"
                  class="game-input uppercase font-mono font-extrabold tracking-[0.22em] text-center"
                  autocomplete="off"
                />
                <button id="join-room-btn" class="game-btn game-btn-ink shrink-0" type="submit">
                  {if @locale == "en", do: "Join", else: "Entrar"}
                </button>
              </form>
            </div>
          </div>
        </section>

        <%!-- Friends Room Builder Sheet --%>
        <section class="game-sheet overflow-hidden">
          <div class="px-5 sm:px-6 py-4 bg-[var(--game-surface-tint)] border-b-2 border-[var(--game-border)] flex flex-wrap items-center justify-between gap-3">
            <div>
              <h2 class="font-display text-xl font-bold flex items-center gap-2">
                <span>🏠</span>
                <span>
                  {if @locale == "en", do: "Create a friends room", else: "Crear sala de amigos"}
                </span>
              </h2>
              <p class="text-sm text-[var(--game-muted)] font-medium">
                {if @locale == "en",
                  do: "Choose 3 to 12 categories, set rounds and timer, then share your link.",
                  else: "Elige de 3 a 12 categorías, ajusta rondas y tiempo, y comparte el enlace."}
              </p>
            </div>

            <span class={[
              "font-display text-sm font-bold px-3 py-1 rounded-full border-2 border-[var(--game-border)]",
              if(length(@selected) >= 3,
                do: "bg-[var(--game-gold)] text-[#1d1a2c]",
                else: "bg-[var(--game-red)] text-white"
              )
            ]}>
              {length(@selected)} / 12
            </span>
          </div>

          <div class="p-5 sm:p-6 space-y-5">
            <form
              phx-change="update_opts"
              phx-submit="noop"
              class="game-inset p-3.5 flex items-center gap-4 flex-wrap"
              id="opts-form"
            >
              <label class="flex items-center gap-2 text-sm font-bold">
                <span>{if @locale == "en", do: "Rounds", else: "Rondas"}</span>
                <input
                  id="max-rounds-input"
                  type="number"
                  name="max_rounds"
                  value={@max_rounds}
                  min="1"
                  max="10"
                  class="game-input !w-18 !py-1.5 text-center font-mono font-extrabold"
                />
              </label>

              <label class="flex items-center gap-2 text-sm font-bold">
                <span>{if @locale == "en", do: "Seconds", else: "Segundos"}</span>
                <input
                  id="round-seconds-input"
                  type="number"
                  name="round_seconds"
                  value={@round_seconds}
                  min="20"
                  max="180"
                  step="10"
                  class="game-input !w-22 !py-1.5 text-center font-mono font-extrabold"
                />
              </label>

              <div class="flex items-center gap-2 sm:ml-auto flex-wrap">
                <button
                  type="button"
                  class="game-btn game-btn-paper game-btn-sm"
                  phx-click="preset_categories"
                  phx-value-preset="classic"
                >
                  {if @locale == "en", do: "Classic (8)", else: "Clásico (8)"}
                </button>
                <button
                  type="button"
                  class="game-btn game-btn-paper game-btn-sm"
                  phx-click="random_categories"
                >
                  🎲 {if @locale == "en", do: "10 random", else: "10 al azar"}
                </button>
                <button
                  type="button"
                  class="text-xs font-bold px-2 py-1 text-[var(--game-muted)] hover:text-[var(--game-red)] cursor-pointer"
                  phx-click="preset_categories"
                  phx-value-preset="clear"
                >
                  {if @locale == "en", do: "Clear", else: "Limpiar"}
                </button>
              </div>
            </form>

            <div class="flex flex-wrap gap-2" id="category-picker">
              <%= for c <- Category.all() do %>
                <% chosen? = c.id in @selected %>
                <button
                  type="button"
                  phx-click="toggle_category"
                  phx-value-id={c.id}
                  aria-pressed={to_string(chosen?)}
                  class={["game-chip", chosen? && "game-chip-active"]}
                >
                  <%= if chosen? do %>
                    <.icon name="hero-check-micro" class="size-3.5 shrink-0" />
                  <% end %>
                  <span>{Category.label(c.id, @locale)}</span>
                </button>
              <% end %>
            </div>

            <button
              id="create-room"
              type="button"
              class="game-btn game-btn-primary game-btn-lg w-full"
              phx-click="create_room"
            >
              <span>
                {if @locale == "en", do: "Create friends room", else: "Crear sala de amigos"}
              </span>
              <.icon name="hero-arrow-right-mini" class="size-5" />
            </button>
          </div>
        </section>

        <%!-- Board-game rule reference strip --%>
        <footer class="game-sheet-sm px-4 py-3 flex flex-wrap items-center justify-center gap-x-6 gap-y-2 text-xs font-bold text-[var(--game-muted)]">
          <span class="inline-flex items-center gap-1.5">
            <span class="inline-flex items-center justify-center px-1.5 py-0.5 rounded-md bg-[var(--game-emerald-soft)] text-[var(--game-emerald)] font-mono font-extrabold">
              +10
            </span>
            {if @locale == "en", do: "Unique word", else: "Palabra única"}
          </span>
          <span class="inline-flex items-center gap-1.5">
            <span class="inline-flex items-center justify-center px-1.5 py-0.5 rounded-md bg-[var(--game-amber-soft)] text-[#b87e00] font-mono font-extrabold">
              +5
            </span>
            {if @locale == "en", do: "Repeated word", else: "Repetida"}
          </span>
          <span class="inline-flex items-center gap-1.5">
            <span class="inline-flex items-center justify-center px-1.5 py-0.5 rounded-md bg-[var(--game-red-soft)] text-[var(--game-red)] font-mono font-extrabold">
              0
            </span>
            {if @locale == "en", do: "Invalid or blank", else: "Inválida o vacía"}
          </span>
          <span class="inline-flex items-center gap-1.5">
            <span class="inline-flex items-center justify-center px-1.5 py-0.5 rounded-md bg-[var(--game-surface-alt)] border border-[var(--game-border-soft)] font-mono font-extrabold">
              10s
            </span>
            {if @locale == "en", do: "Grace after STOP!", else: "Gracia tras ¡STOP!"}
          </span>
        </footer>
      </div>
    </Layouts.app>
    """
  end
end
