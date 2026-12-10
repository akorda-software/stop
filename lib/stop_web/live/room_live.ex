defmodule StopWeb.RoomLive do
  use StopWeb, :live_view

  alias Phoenix.PubSub
  alias Stop.Games.{Category, Dictionary, GameServer, Manager, Scoring}

  @impl true
  def mount(%{"code" => raw_code}, _session, socket) do
    code = Manager.normalize_code(raw_code)
    player_id = socket.assigns.player_id
    raw_nick = String.trim(socket.assigns.nickname || "")

    case Manager.get(code) do
      {:ok, initial_game} ->
        existing_player = Enum.find(initial_game.players, &(&1.id == player_id))
        default_nick = if initial_game.locale == "en", do: "Player", else: "Jugador"

        nickname =
          cond do
            existing_player && existing_player.nickname != "" -> existing_player.nickname
            raw_nick != "" -> raw_nick
            true -> default_nick
          end

        avatar =
          if existing_player && existing_player.avatar != "",
            do: existing_player.avatar,
            else: socket.assigns.avatar

        join_result =
          if connected?(socket) do
            PubSub.subscribe(Stop.PubSub, GameServer.topic(code))
            :timer.send_interval(1000, :tick)
            Manager.join(code, player_id, nickname, avatar, self())
          else
            {:ok, initial_game}
          end

        case join_result do
          {:ok, game} ->
            existing_words =
              if game.status == :playing and game.round do
                get_in(game, [:round, :answers, player_id]) || %{}
              else
                %{}
              end

            socket =
              socket
              |> assign(:code, code)
              |> assign(:game, game)
              |> assign(:locale, game.locale)
              |> assign(:avatar, avatar)
              |> assign(:page_title, room_title(game))
              |> assign(:words, existing_words)
              |> assign(:last_round_number, game.round_number)
              |> assign(:now, System.system_time(:second))
              |> assign(:error, nil)
              |> assign(:saved_nick, nickname)

            socket =
              if connected?(socket),
                do: push_event(socket, "persist_player", %{last_room: code}),
                else: socket

            {:ok, socket}

          {:error, :room_full} ->
            msg =
              if initial_game.locale == "en",
                do: "Room #{code} is full.",
                else: "La sala #{code} está llena."

            {:ok, socket |> put_flash(:error, msg) |> push_navigate(to: ~p"/")}

          {:error, _} ->
            {:ok, room_expired_redirect(socket, code)}
        end

      {:error, _} ->
        {:ok, room_expired_redirect(socket, code)}
    end
  end

  @impl true
  def handle_info({:game_updated, game}, socket) do
    round_changed? =
      game.round_number != socket.assigns.last_round_number or game.status == :lobby

    words =
      if round_changed? do
        %{}
      else
        socket.assigns.words
      end

    error = if round_changed?, do: nil, else: socket.assigns.error

    {:noreply,
     socket
     |> assign(:game, game)
     |> assign(:page_title, room_title(game))
     |> assign(:words, words)
     |> assign(:last_round_number, game.round_number)
     |> assign(:now, System.system_time(:second))
     |> assign(:error, error)}
  end

  def handle_info(:tick, socket) do
    if socket.assigns.game.status == :playing do
      {:noreply, assign(socket, :now, System.system_time(:second))}
    else
      {:noreply, socket}
    end
  end

  @impl true
  def handle_event("save_nick", %{"nickname" => nick}, socket) do
    default_nick = if socket.assigns.game.locale == "en", do: "Player", else: "Jugador"
    nick = nick |> to_string() |> String.trim() |> String.slice(0, 20)
    nick = if nick == "", do: default_nick, else: nick

    case Manager.join(
           socket.assigns.code,
           socket.assigns.player_id,
           nick,
           socket.assigns.avatar
         ) do
      {:ok, game} ->
        {:noreply,
         socket
         |> assign(:game, game)
         |> assign(:saved_nick, nick)
         |> push_event("persist_player", %{nickname: nick})}

      {:error, :not_found} ->
        {:noreply, room_expired_redirect(socket, socket.assigns.code)}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("reclaim", %{"target-id" => target_id}, socket) do
    code = socket.assigns.code

    case GameServer.reclaim(code, socket.assigns.player_id, target_id, self()) do
      {:ok, game} ->
        reclaimed = Enum.find(game.players, &(&1.id == target_id))
        nick = (reclaimed && reclaimed.nickname) || socket.assigns.saved_nick
        avatar = (reclaimed && reclaimed.avatar) || socket.assigns.avatar

        restored_words =
          if game.status == :playing and game.round do
            get_in(game, [:round, :answers, target_id]) || %{}
          else
            %{}
          end

        {:noreply,
         socket
         |> assign(:player_id, target_id)
         |> assign(:saved_nick, nick)
         |> assign(:avatar, avatar)
         |> assign(:game, game)
         |> assign(:words, restored_words)
         |> assign(:error, nil)
         |> push_event("persist_player", %{
           player_id: target_id,
           nickname: nick,
           avatar: avatar,
           last_room: code
         })}

      {:error, :already_connected} ->
        {:noreply, assign(socket, :error, t(socket.assigns.game.locale, :already_connected))}

      {:error, :not_found} ->
        {:noreply, room_expired_redirect(socket, code)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("start", _, socket) do
    case GameServer.start_game(socket.assigns.code, socket.assigns.player_id) do
      {:ok, game} ->
        {:noreply,
         socket
         |> assign(:game, game)
         |> assign(:words, %{})
         |> assign(:last_round_number, game.round_number)
         |> assign(:error, nil)}

      {:error, :need_players} ->
        {:noreply, assign(socket, :error, t(socket.assigns.game.locale, :need_players))}

      {:error, :only_host} ->
        {:noreply, assign(socket, :error, t(socket.assigns.game.locale, :only_host))}

      {:error, :not_found} ->
        {:noreply, room_expired_redirect(socket, socket.assigns.code)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("change_word", %{"words" => words}, socket) when is_map(words) do
    if stopper?(socket.assigns.game, socket.assigns.player_id) do
      {:noreply, socket}
    else
      merged = Map.merge(socket.assigns.words, words)
      GameServer.submit(socket.assigns.code, socket.assigns.player_id, merged)
      {:noreply, socket |> assign(:words, merged) |> assign(:error, nil)}
    end
  end

  def handle_event("change_word", _params, socket), do: {:noreply, socket}

  def handle_event("submit_all", %{"words" => words}, socket) when is_map(words) do
    if stopper?(socket.assigns.game, socket.assigns.player_id) do
      {:noreply, socket}
    else
      merged = Map.merge(socket.assigns.words, words)
      GameServer.submit(socket.assigns.code, socket.assigns.player_id, merged)
      {:noreply, assign(socket, :words, merged)}
    end
  end

  def handle_event("submit_all", _params, socket), do: {:noreply, socket}

  def handle_event("stop", _, socket) do
    case GameServer.stop(socket.assigns.code, socket.assigns.player_id, socket.assigns.words) do
      {:ok, game} ->
        {:noreply, socket |> assign(:game, game) |> assign(:error, nil)}

      {:error, :empty_answers} ->
        {:noreply, assign(socket, :error, t(socket.assigns.game.locale, :empty_answers))}

      {:error, :not_found} ->
        {:noreply, room_expired_redirect(socket, socket.assigns.code)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event(
        "toggle_override",
        %{"player-id" => target_pid, "category" => cat},
        socket
      ) do
    case GameServer.toggle_override(
           socket.assigns.code,
           socket.assigns.player_id,
           target_pid,
           cat
         ) do
      {:ok, game} ->
        {:noreply, socket |> assign(:game, game) |> assign(:error, nil)}

      {:error, :not_found} ->
        {:noreply, room_expired_redirect(socket, socket.assigns.code)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("next", _, socket) do
    case GameServer.next_round(socket.assigns.code, socket.assigns.player_id) do
      {:ok, game} ->
        {:noreply,
         socket
         |> assign(:game, game)
         |> assign(:words, %{})
         |> assign(:last_round_number, game.round_number)
         |> assign(:error, nil)}

      {:error, :only_host} ->
        {:noreply, assign(socket, :error, t(socket.assigns.game.locale, :only_host_next))}

      {:error, :not_found} ->
        {:noreply, room_expired_redirect(socket, socket.assigns.code)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("play_again", _, socket) do
    case GameServer.play_again(socket.assigns.code, socket.assigns.player_id) do
      {:ok, game} ->
        {:noreply,
         socket
         |> assign(:game, game)
         |> assign(:words, %{})
         |> assign(:last_round_number, game.round_number)
         |> assign(:error, nil)}

      {:error, :only_host} ->
        {:noreply, assign(socket, :error, t(socket.assigns.game.locale, :only_host))}

      {:error, :not_found} ->
        {:noreply, room_expired_redirect(socket, socket.assigns.code)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  defp room_expired_redirect(socket, code) do
    msg =
      if socket.assigns[:locale] == "en",
        do: "Room #{code} does not exist or has expired.",
        else: "La sala #{code} no existe o ya terminó."

    socket
    |> push_event("persist_player", %{last_room: ""})
    |> put_flash(:error, msg)
    |> push_navigate(to: ~p"/")
  end

  defp room_title(%{status: :playing, round: %{letter: letter}, locale: "en"}),
    do: "Letter #{letter} · STOP!"

  defp room_title(%{status: :playing, round: %{letter: letter}}),
    do: "Letra #{letter} · STOP!"

  defp room_title(%{code: code, locale: "en"}), do: "Room #{code} · STOP!"
  defp room_title(%{code: code}), do: "Sala #{code} · STOP!"

  defp stopper?(%{round: %{status: :grace, stopped_by: pid}}, pid), do: true
  defp stopper?(_, _), do: false

  defp seconds_left(game, now) do
    case game.round do
      %{deadline: dl} when is_integer(dl) -> max(0, dl - now)
      _ -> 0
    end
  end

  defp timer_pct(game, now) do
    total =
      case game.round do
        %{status: :grace} -> max(game.grace_seconds, 1)
        _ -> max(game.round_seconds, 1)
      end

    left = seconds_left(game, now)
    min(100, max(0, round(left * 100 / total)))
  end

  defp filled_count(words, categories) do
    Enum.count(categories, fn cat ->
      words |> Map.get(cat, "") |> to_string() |> String.trim() != ""
    end)
  end

  defp player_name(players, pid) do
    case Enum.find(players, &(&1.id == pid)) do
      nil -> ""
      p -> "#{p.avatar} #{p.nickname}"
    end
  end

  defp word_input_state("", _letter), do: :empty

  defp word_input_state(word, letter) do
    key = Dictionary.compact(word)

    cond do
      key == "" -> :empty
      not Dictionary.starts_with_letter?(word, letter) -> :wrong_letter
      String.length(key) < 2 -> :too_short
      true -> :ready
    end
  end

  defp cell_note(%{reason: :fuzzy, matched: matched}, _locale) when is_binary(matched) do
    "≈ #{matched}"
  end

  defp cell_note(%{reason: reason}, locale), do: reason_label(reason, locale)

  defp reason_label(:wrong_letter, "en"), do: "Wrong letter"
  defp reason_label(:wrong_letter, _), do: "Otra letra"
  defp reason_label(:not_in_dictionary, "en"), do: "Not in dict."
  defp reason_label(:not_in_dictionary, _), do: "No en dicc."
  defp reason_label(:too_short, "en"), do: "Too short"
  defp reason_label(:too_short, _), do: "Muy corta"
  defp reason_label(:manual_accept, "en"), do: "Accepted"
  defp reason_label(:manual_accept, _), do: "Aceptada"
  defp reason_label(:manual_reject, "en"), do: "Rejected"
  defp reason_label(:manual_reject, _), do: "Rechazada"
  defp reason_label(_, _), do: nil

  defp t("en", :need_players), do: "Need at least 2 players to start"
  defp t(_, :need_players), do: "Faltan jugadores (mínimo 2)"
  defp t("en", :only_host), do: "Only the host can start the game"
  defp t(_, :only_host), do: "Solo el anfitrión puede empezar"
  defp t("en", :only_host_next), do: "Only the host can advance the round"
  defp t(_, :only_host_next), do: "Solo el anfitrión puede pasar de ronda"
  defp t("en", :empty_answers), do: "Write at least one word before pressing STOP!"
  defp t(_, :empty_answers), do: "Escribe al menos una palabra antes de pulsar ¡STOP!"
  defp t("en", :already_connected), do: "That player is already connected"
  defp t(_, :already_connected), do: "Ese usuario ya está conectado"

  defp reclaimable_players(game, current_pid) do
    me = Enum.find(game.players, &(&1.id == current_pid))
    can_switch? = is_nil(me) or me.score == 0

    if can_switch? do
      Enum.filter(game.players, &(not &1.connected and &1.id != current_pid))
    else
      []
    end
  end

  @impl true
  def render(assigns) do
    reclaimable = reclaimable_players(assigns.game, assigns.player_id)
    assigns = assign(assigns, :reclaimable, reclaimable)

    ~H"""
    <Layouts.app flash={@flash}>
      <div class="max-w-4xl mx-auto space-y-5 pb-28" id={"room-#{@code}"} phx-hook="LocalPlayer">
        <%!-- Top room navigation strip --%>
        <div class="flex items-center justify-between flex-wrap gap-3">
          <.link navigate={~p"/"} class="game-btn game-btn-paper game-btn-sm">
            <.icon name="hero-arrow-left-mini" class="size-4" />
            <span>{if @game.locale == "en", do: "Home", else: "Inicio"}</span>
          </.link>

          <button
            id="copy-code-btn"
            type="button"
            phx-hook="CopyButton"
            data-copy-text={@code}
            data-copied-label={if @game.locale == "en", do: "Copied!", else: "¡Copiado!"}
            title={if @game.locale == "en", do: "Copy room code", else: "Copiar código"}
            class="game-btn game-btn-primary game-btn-sm font-mono tracking-[0.18em]"
          >
            <span>{@code}</span>
            <.icon name="hero-clipboard-document-mini" class="size-4" />
          </button>

          <div class="player-pill player-pill-me">
            <span class="text-base">{@avatar}</span>
            <span>{@saved_nick}</span>
          </div>
        </div>

        <%= if @reclaimable != [] do %>
          <div
            id="reclaim-banner"
            class="game-sheet-sm px-4 py-3 bg-[var(--game-surface-gold)] border-[var(--game-gold-dark)] space-y-2"
          >
            <div class="text-xs font-extrabold text-[var(--game-ink)]">
              {if @game.locale == "en",
                do: "Got disconnected or switched device? Reclaim your player:",
                else: "¿Te desconectaste o cambiaste de dispositivo? Recupera tu usuario:"}
            </div>
            <div class="flex flex-wrap gap-2">
              <%= for p <- @reclaimable do %>
                <button
                  type="button"
                  phx-click="reclaim"
                  phx-value-target-id={p.id}
                  id={"reclaim-#{p.id}"}
                  class="game-btn game-btn-paper game-btn-sm"
                >
                  <span>{p.avatar}</span>
                  <span>{p.nickname}</span>
                  <%= if p.score > 0 do %>
                    <span class="font-mono text-xs text-[var(--game-cobalt)]">
                      {p.score} pts
                    </span>
                  <% end %>
                </button>
              <% end %>
            </div>
          </div>
        <% end %>

        <%= if @error do %>
          <div
            id="room-error"
            role="alert"
            class="game-sheet-sm px-4 py-3 flex items-center gap-3 bg-[var(--game-amber-soft)] border-[var(--game-gold-dark)]"
          >
            <span class="size-7 rounded-full bg-[var(--game-gold)] text-[#1d1a2c] inline-flex items-center justify-center shrink-0">
              <.icon name="hero-exclamation-triangle-mini" class="size-4" />
            </span>
            <span class="font-bold text-sm">{@error}</span>
          </div>
        <% end %>

        <%= cond do %>
          <% @game.status == :lobby -> %>
            <.lobby game={@game} player_id={@player_id} saved_nick={@saved_nick} />
          <% @game.status == :finished -> %>
            <.final game={@game} player_id={@player_id} />
          <% @game.status == :playing -> %>
            <.play game={@game} player_id={@player_id} words={@words} now={@now} />
          <% @game.status == :review and not is_nil(@game.round) -> %>
            <.review game={@game} player_id={@player_id} />
          <% true -> %>
            <.lobby game={@game} player_id={@player_id} saved_nick={@saved_nick} />
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  attr :game, :map, required: true
  attr :player_id, :string, required: true
  attr :words, :map, required: true
  attr :now, :integer, required: true

  def play(assigns) do
    left = seconds_left(assigns.game, assigns.now)
    pct = timer_pct(assigns.game, assigns.now)
    grace? = assigns.game.round.status == :grace
    urgent? = grace? or left <= 10
    locked? = stopper?(assigns.game, assigns.player_id)
    filled = filled_count(assigns.words, assigns.game.round.categories)
    total_cats = length(assigns.game.round.categories)

    assigns =
      assigns
      |> assign(:left, left)
      |> assign(:pct, pct)
      |> assign(:grace?, grace?)
      |> assign(:urgent?, urgent?)
      |> assign(:locked?, locked?)
      |> assign(:filled, filled)
      |> assign(:total_cats, total_cats)

    ~H"""
    <div class="space-y-5">
      <%!-- Game HUD: Wooden Letter Tile + Countdown Bar + Players --%>
      <section class="game-sheet p-4 sm:p-5 space-y-4">
        <div class="flex items-center gap-4 sm:gap-5 flex-wrap sm:flex-nowrap">
          <%!-- Signature physical letter tile --%>
          <div
            id="round-letter"
            class="letter-tile size-22 sm:size-25 flex flex-col items-center justify-center shrink-0 select-none"
          >
            <span class="text-[10px] font-extrabold uppercase tracking-wider text-[#6e5c3d] leading-none mb-0.5">
              {if @game.locale == "en", do: "Letter", else: "Letra"}
            </span>
            <span class="text-5xl sm:text-6xl font-bold leading-none">{@game.round.letter}</span>
            <span class="absolute bottom-1.5 right-2 font-mono text-[10px] font-extrabold text-[#6e5c3d]">
              10
            </span>
          </div>

          <div class="flex-1 min-w-52 space-y-2.5">
            <div class="flex items-center justify-between gap-2">
              <div class="flex items-center gap-2">
                <span class="font-display text-lg sm:text-xl font-bold">
                  {if @game.locale == "en", do: "Round", else: "Ronda"} {@game.round_number}
                </span>
                <span class="text-xs font-extrabold px-2 py-0.5 rounded-full bg-[var(--game-surface-alt)] border border-[var(--game-border-soft)] text-[var(--game-muted)]">
                  {@game.round_number}/{@game.max_rounds}
                </span>
              </div>

              <div
                id="round-timer"
                class={[
                  "font-mono text-2xl sm:text-3xl font-extrabold tabular-nums px-3 py-0.5 rounded-xl border-2",
                  cond do
                    @urgent? ->
                      "bg-[var(--game-red-soft)] border-[var(--game-red)] text-[var(--game-red)]"

                    @left <= 20 ->
                      "bg-[var(--game-amber-soft)] border-[var(--game-gold-dark)] text-[#b87e00]"

                    true ->
                      "bg-[var(--game-surface-alt)] border-[var(--game-border-soft)] text-[var(--game-ink)]"
                  end
                ]}
              >
                {@left}s
              </div>
            </div>

            <div class="timer-track">
              <div
                class={[
                  "timer-fill",
                  @urgent? && "timer-fill-urgent bg-[var(--game-red)]",
                  (not @urgent? and @left <= 20) && "bg-[var(--game-gold)]",
                  (not @urgent? and @left > 20) && "bg-[var(--game-cobalt)]"
                ]}
                style={"width: #{@pct}%"}
              >
              </div>
            </div>

            <%= if @grace? do %>
              <div
                id="grace-banner"
                class="flex items-center gap-2 px-3 py-1.5 rounded-xl bg-[var(--game-red-soft)] border border-[var(--game-red)] text-sm font-extrabold text-[var(--game-red)]"
              >
                <span>🚨</span>
                <span>
                  <%= if @locked? do %>
                    {if @game.locale == "en",
                      do: "You slammed STOP! Waiting #{@left}s for everyone else…",
                      else: "¡Pulsaste ¡STOP!! Esperando #{@left}s al resto…"}
                  <% else %>
                    {player_name(@game.players, @game.round.stopped_by)} {if @game.locale == "en",
                      do: "slammed STOP! Finish fast: #{@left}s",
                      else: "pulsó ¡STOP! Termina rápido: #{@left}s"}
                  <% end %>
                </span>
              </div>
            <% end %>
          </div>
        </div>

        <div class="flex flex-wrap gap-2 pt-3 border-t-2 border-dashed border-[var(--game-border-soft)]">
          <%= for p <- @game.players do %>
            <div
              class={[
                "player-pill",
                p.id == @player_id && "player-pill-me",
                not p.connected && "opacity-45"
              ]}
              title={p.nickname}
            >
              <span>{p.avatar}</span>
              <span>{p.nickname}</span>
              <span class="font-mono text-xs px-1.5 py-0.5 rounded-md bg-[var(--game-surface-alt)] border border-[var(--game-border-soft)]">
                {p.score}
              </span>
            </div>
          <% end %>
        </div>
      </section>

      <%!-- Ruled answer sheet --%>
      <form
        phx-change="change_word"
        phx-submit="submit_all"
        id={"words-form-r#{@game.round_number}"}
        class="grid sm:grid-cols-2 gap-3.5"
      >
        <%= for {cat, idx} <- Enum.with_index(@game.round.categories) do %>
          <% val = Map.get(@words, cat, "") %>
          <% state = word_input_state(val, @game.round.letter) %>
          <label class={[
            "notebook-card block",
            state == :ready && "notebook-card-ready",
            state == :wrong_letter && "notebook-card-wrong"
          ]}>
            <div class="flex items-center justify-between gap-2 mb-1.5">
              <span class="font-display text-base font-bold">
                {Category.label(cat, @game.locale)}
              </span>

              <%= cond do %>
                <% state == :ready -> %>
                  <span class="inline-flex items-center gap-1 text-xs font-extrabold text-[var(--game-emerald)]">
                    <.icon name="hero-check-circle-mini" class="size-4" />
                    <span>OK</span>
                  </span>
                <% state == :wrong_letter -> %>
                  <span class="text-xs font-extrabold text-[var(--game-red)]">
                    {if @game.locale == "en",
                      do: "Must start with #{@game.round.letter}",
                      else: "Empieza por #{@game.round.letter}"}
                  </span>
                <% true -> %>
                  <span class="text-xs font-semibold text-[var(--game-muted)]">
                    {Category.hint(cat, @game.locale)}
                  </span>
              <% end %>
            </div>

            <input
              name={"words[#{cat}]"}
              value={val}
              data-cat={cat}
              placeholder={@game.round.letter <> "…"}
              maxlength="40"
              autocomplete="off"
              autocapitalize="sentences"
              disabled={@locked?}
              autofocus={idx == 0 and not @locked?}
              class={[
                "game-input",
                @locked? && "opacity-70 cursor-not-allowed"
              ]}
            />
          </label>
        <% end %>
      </form>

      <%!-- Floating tactile STOP! buzzer bar --%>
      <div class="sticky bottom-3 z-20 game-sheet-sm p-3 flex items-center gap-3">
        <div class="px-3 py-2 rounded-xl bg-[var(--game-surface-alt)] border border-[var(--game-border-soft)] text-center shrink-0">
          <div class="font-mono text-lg font-extrabold leading-none tabular-nums">
            <span class="text-[var(--game-cobalt)]">{@filled}</span><span class="text-[var(--game-muted)]">/{@total_cats}</span>
          </div>
          <div class="text-[10px] font-bold text-[var(--game-muted)] mt-0.5">
            {if @game.locale == "en", do: "filled", else: "rellenas"}
          </div>
        </div>

        <%= cond do %>
          <% @locked? -> %>
            <button
              id="stop-btn"
              type="button"
              disabled
              class="game-btn game-btn-ink game-btn-lg flex-1"
            >
              <span>
                {if @game.locale == "en",
                  do: "STOP! locked (#{@left}s)",
                  else: "¡STOP! enviado (#{@left}s)"}
              </span>
            </button>
          <% @grace? -> %>
            <button
              id="stop-btn"
              type="button"
              disabled
              class="game-btn game-btn-gold game-btn-lg flex-1"
            >
              <span>
                {if @game.locale == "en",
                  do: "Hurry! #{@left}s left",
                  else: "¡Corre! Quedan #{@left}s"}
              </span>
            </button>
          <% true -> %>
            <button
              id="stop-btn"
              type="button"
              class="game-btn game-btn-stop game-btn-lg flex-1 text-xl sm:text-2xl"
              phx-click="stop"
            >
              <span>🛑</span>
              <span>{if @game.locale == "en", do: "STOP!", else: "¡STOP!"}</span>
            </button>
        <% end %>
      </div>
    </div>
    """
  end

  attr :game, :map, required: true
  attr :player_id, :string, required: true

  def review(assigns) do
    can_override? =
      assigns.game.kind == :friends and assigns.player_id == assigns.game.host_id

    assigns = assign(assigns, :can_override?, can_override?)

    ~H"""
    <div class="space-y-5">
      <section class="game-sheet p-5 flex flex-wrap items-center justify-between gap-4">
        <div class="flex items-center gap-3.5">
          <div class="letter-tile size-15 flex items-center justify-center text-3xl font-bold shrink-0">
            {@game.round.letter}
          </div>
          <div>
            <h2 class="font-display text-2xl font-bold leading-tight">
              {if @game.locale == "en", do: "Round", else: "Ronda"} {@game.round.number}/{@game.max_rounds}
            </h2>
            <p class="text-sm font-medium text-[var(--game-muted)]">
              <%= if @can_override? do %>
                {if @game.locale == "en",
                  do: "Host controls: click Accept/Reject on any matching-letter word.",
                  else:
                    "Control de anfitrión: pulsa Aceptar/Rechazar en cualquier palabra con la letra correcta."}
              <% else %>
                {if @game.locale == "en",
                  do: "Everyone's answers and points for this round.",
                  else: "Respuestas y puntos de todos en esta ronda."}
              <% end %>
            </p>
          </div>
        </div>

        <div>
          <%= if @game.kind == :friends and @player_id != @game.host_id do %>
            <div class="player-pill">
              <span class="loading loading-dots loading-xs text-[var(--game-cobalt)]"></span>
              <span>
                {if @game.locale == "en",
                  do: "Waiting for host…",
                  else: "Esperando al anfitrión…"}
              </span>
            </div>
          <% else %>
            <button
              class="game-btn game-btn-primary"
              phx-click="next"
              id="next-round"
              type="button"
            >
              <span>
                <%= if @game.round_number >= @game.max_rounds do %>
                  {if @game.locale == "en", do: "See final result", else: "Ver resultado final"}
                <% else %>
                  {if @game.locale == "en", do: "Next round", else: "Siguiente ronda"}
                <% end %>
              </span>
              <.icon name="hero-arrow-right-mini" class="size-5" />
            </button>
          <% end %>
        </div>
      </section>

      <.round_table game={@game} player_id={@player_id} can_override?={@can_override?} />

      <.scoreboard game={@game} />
    </div>
    """
  end

  attr :game, :map, required: true
  attr :player_id, :string, required: true
  attr :saved_nick, :string, required: true

  def lobby(assigns) do
    is_host? = assigns.game.kind != :friends or assigns.player_id == assigns.game.host_id
    enough_players? = Enum.count(assigns.game.players, & &1.connected) >= 2
    share_url = "#{StopWeb.Endpoint.url()}/sala/#{assigns.game.code}"
    code_chars = String.graphemes(assigns.game.code)

    assigns =
      assigns
      |> assign(:is_host?, is_host?)
      |> assign(:enough_players?, enough_players?)
      |> assign(:share_url, share_url)
      |> assign(:code_chars, code_chars)

    ~H"""
    <section class="game-sheet overflow-hidden">
      <%!-- Lobby top header band --%>
      <div class="px-5 sm:px-6 py-4 bg-[var(--game-surface-tint)] border-b-2 border-[var(--game-border)] flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 class="font-display text-2xl font-bold">
            {if @game.locale == "en", do: "Game lobby", else: "Sala de espera"}
          </h1>
          <p class="text-sm font-semibold text-[var(--game-muted)]">
            {@game.max_rounds} {if @game.locale == "en", do: "rounds", else: "rondas"} · {@game.round_seconds}s · {length(
              @game.categories
            )} {if @game.locale == "en", do: "categories", else: "categorías"}
          </p>
        </div>

        <span class="font-display text-sm font-bold px-3.5 py-1 rounded-full bg-[var(--game-gold)] text-[#1d1a2c] border-2 border-[var(--game-border)]">
          {length(@game.players)} {if @game.locale == "en", do: "players", else: "jugadores"}
        </span>
      </div>

      <div class="p-5 sm:p-6 space-y-6">
        <%!-- Giant physical code tiles + copy invite link --%>
        <div class="game-inset p-4 sm:p-5 space-y-4 text-center">
          <div class="text-xs font-extrabold uppercase tracking-wider text-[var(--game-muted)]">
            {if @game.locale == "en",
              do: "Share this code or link with friends",
              else: "Comparte este código o enlace con tus amigos"}
          </div>

          <div class="flex items-center justify-center gap-1.5 sm:gap-2">
            <%= for ch <- @code_chars do %>
              <span class="mini-tile size-10 sm:size-12 text-2xl sm:text-3xl font-mono">
                {ch}
              </span>
            <% end %>
          </div>

          <div class="flex flex-col sm:flex-row gap-2 max-w-xl mx-auto">
            <input
              id="share-link"
              readonly
              value={@share_url}
              class="game-input !py-2 font-mono text-xs sm:text-sm text-center sm:text-left"
            />
            <button
              id="copy-link-btn"
              type="button"
              phx-hook="CopyButton"
              data-copy-text={@share_url}
              data-copied-label={if @game.locale == "en", do: "Copied!", else: "¡Copiado!"}
              class="game-btn game-btn-gold shrink-0"
            >
              <.icon name="hero-link-mini" class="size-4" />
              <span>{if @game.locale == "en", do: "Copy link", else: "Copiar enlace"}</span>
            </button>
          </div>
        </div>

        <%!-- Players around the table --%>
        <div class="space-y-2.5">
          <div class="text-xs font-extrabold uppercase tracking-wider text-[var(--game-muted)]">
            {if @game.locale == "en", do: "Players at the table", else: "Jugadores en la mesa"}
          </div>
          <div class="flex flex-wrap gap-2.5" id="lobby-players">
            <%= for p <- @game.players do %>
              <div class={[
                "player-pill !py-2 !px-3.5 text-sm",
                p.id == @player_id && "player-pill-me",
                not p.connected && "opacity-45"
              ]}>
                <span class={[
                  "size-2.5 rounded-full",
                  if(p.connected, do: "bg-[var(--game-emerald)]", else: "bg-[var(--game-muted)]")
                ]}></span>
                <span class="text-lg">{p.avatar}</span>
                <span>{p.nickname}</span>
                <%= if p.id == @game.host_id do %>
                  <span title={if @game.locale == "en", do: "Host", else: "Anfitrión"}>👑</span>
                <% end %>
              </div>
            <% end %>
          </div>
        </div>

        <%!-- Categories in play --%>
        <div class="space-y-2">
          <div class="text-xs font-extrabold uppercase tracking-wider text-[var(--game-muted)]">
            {if @game.locale == "en", do: "Categories", else: "Categorías"}
          </div>
          <div class="flex flex-wrap gap-1.5">
            <%= for cat <- @game.categories do %>
              <span class="px-2.5 py-1 rounded-lg text-xs font-bold bg-[var(--game-surface-alt)] border border-[var(--game-border-soft)]">
                {Category.label(cat, @game.locale)}
              </span>
            <% end %>
          </div>
        </div>

        <%!-- Inline nick editor --%>
        <form phx-submit="save_nick" class="flex gap-2 items-center max-w-sm" id="lobby-nick">
          <input
            name="nickname"
            value={@saved_nick}
            maxlength="20"
            placeholder={if @game.locale == "en", do: "Your name", else: "Tu nombre"}
            class="game-input !py-2 text-sm flex-1"
          />
          <button class="game-btn game-btn-paper game-btn-sm shrink-0" type="submit">
            {if @game.locale == "en", do: "Update", else: "Cambiar"}
          </button>
        </form>

        <%!-- Start CTA --%>
        <div class="pt-1">
          <%= if @is_host? do %>
            <button
              class="game-btn game-btn-primary game-btn-lg w-full"
              phx-click="start"
              id="start-game"
              type="button"
              disabled={not @enough_players?}
            >
              <%= if @enough_players? do %>
                <span>🚀</span>
                <span>{if @game.locale == "en", do: "Start game!", else: "¡Empezar partida!"}</span>
              <% else %>
                <span>
                  {if @game.locale == "en",
                    do: "Waiting for at least 1 more player…",
                    else: "Esperando al menos a 1 jugador más…"}
                </span>
              <% end %>
            </button>
          <% else %>
            <div class="game-inset px-4 py-3.5 flex items-center justify-center gap-2.5 text-sm font-bold text-[var(--game-muted)]">
              <span class="loading loading-dots loading-sm text-[var(--game-cobalt)]"></span>
              <span>
                {if @game.locale == "en",
                  do: "Waiting for the host to start the game…",
                  else: "Esperando al anfitrión para empezar…"}
              </span>
            </div>
          <% end %>
        </div>
      </div>
    </section>
    """
  end

  attr :game, :map, required: true
  attr :player_id, :string, required: true
  attr :can_override?, :boolean, default: false

  def round_table(assigns) do
    ~H"""
    <div class="game-sheet overflow-hidden">
      <div class="overflow-x-auto">
        <table class="score-table text-sm" id="round-table">
          <thead>
            <tr>
              <th class="sticky left-0 z-10 text-left min-w-32">
                {if @game.locale == "en", do: "Category", else: "Categoría"}
              </th>
              <%= for p <- @game.players do %>
                <% round_pts = get_in(@game.round, [:result, :per_player, p.id]) || 0 %>
                <th class="text-left min-w-36">
                  <div class="flex items-center gap-1.5">
                    <span class="text-base">{p.avatar}</span>
                    <span class="truncate max-w-28">{p.nickname}</span>
                  </div>
                  <div class="font-mono text-xs font-bold text-[var(--game-muted)] mt-0.5">
                    <span class="text-[var(--game-cobalt)]">+{round_pts}</span> · {p.score} pts
                  </div>
                </th>
              <% end %>
            </tr>
          </thead>
          <tbody>
            <%= for cat <- @game.round.categories do %>
              <tr>
                <td class="font-display font-bold sticky left-0 z-10 bg-[var(--game-surface)] border-r border-[var(--game-border-soft)]">
                  {Category.label(cat, @game.locale)}
                </td>
                <%= for p <- @game.players do %>
                  <% cell =
                    get_in(@game.round, [:result, :per_cell, p.id, cat]) ||
                      %{word: "", valid: false, points: 0, reason: :empty, overridden: false} %>
                  <% toggleable? =
                    @can_override? and Scoring.can_override?(cell.word, @game.round.letter) %>
                  <% tag = cell_note(cell, @game.locale) %>
                  <td class={[
                    cell.points == 10 && "score-cell-10",
                    cell.points == 5 && "score-cell-5"
                  ]}>
                    <div class="flex items-start justify-between gap-2">
                      <div class="min-w-0">
                        <div class={[
                          "font-bold break-words",
                          cell.word == "" && "text-[var(--game-muted)] opacity-50",
                          (cell.word != "" and not cell.valid) &&
                            "line-through text-[var(--game-muted)]"
                        ]}>
                          {if cell.word == "", do: "—", else: cell.word}
                        </div>
                        <%= if tag do %>
                          <div class={[
                            "text-[11px] font-bold mt-0.5",
                            if((cell.overridden or cell.reason == :fuzzy) and cell.valid,
                              do: "text-[var(--game-emerald)]",
                              else: "text-[var(--game-muted)]"
                            )
                          ]}>
                            {tag}
                          </div>
                        <% end %>
                      </div>

                      <div class="flex flex-col items-end gap-1 shrink-0">
                        <span class={[
                          "font-mono text-xs font-extrabold px-2 py-0.5 rounded-md tabular-nums",
                          cell.points == 10 && "bg-[var(--game-emerald)] text-white",
                          cell.points == 5 && "bg-[var(--game-gold)] text-[#1d1a2c]",
                          cell.points == 0 &&
                            "bg-[var(--game-surface-alt)] text-[var(--game-muted)] border border-[var(--game-border-soft)]"
                        ]}>
                          +{cell.points}
                        </span>
                        <%= if toggleable? do %>
                          <button
                            type="button"
                            phx-click="toggle_override"
                            phx-value-player-id={p.id}
                            phx-value-category={cat}
                            class="text-[11px] font-extrabold text-[var(--game-cobalt)] hover:underline cursor-pointer"
                          >
                            {if cell.valid,
                              do: if(@game.locale == "en", do: "Reject", else: "Rechazar"),
                              else: if(@game.locale == "en", do: "Accept", else: "Aceptar")}
                          </button>
                        <% end %>
                      </div>
                    </div>
                  </td>
                <% end %>
              </tr>
            <% end %>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  attr :game, :map, required: true

  def scoreboard(assigns) do
    ranked = Enum.sort_by(assigns.game.players, & &1.score, :desc)
    assigns = assign(assigns, :ranked, ranked)

    ~H"""
    <section class="game-sheet p-5 space-y-3">
      <h3 class="font-display text-lg font-bold flex items-center gap-2">
        <span>🏆</span>
        <span>{if @game.locale == "en", do: "Standings", else: "Clasificación"}</span>
      </h3>
      <div class="space-y-2">
        <%= for {p, idx} <- Enum.with_index(@ranked) do %>
          <div class={[
            "flex items-center justify-between rounded-xl px-3.5 py-2.5 border-2",
            if(idx == 0 and p.score > 0,
              do: "bg-[var(--game-surface-gold)] border-[var(--game-gold-dark)]",
              else: "bg-[var(--game-surface-alt)] border-[var(--game-border-soft)]"
            )
          ]}>
            <div class="flex items-center gap-3">
              <span class="w-7 text-center text-lg font-extrabold">
                <%= cond do %>
                  <% idx == 0 -> %>
                    🥇
                  <% idx == 1 -> %>
                    🥈
                  <% idx == 2 -> %>
                    🥉
                  <% true -> %>
                    <span class="text-sm font-mono text-[var(--game-muted)]">{idx + 1}</span>
                <% end %>
              </span>
              <span class="text-xl">{p.avatar}</span>
              <span class="font-extrabold">{p.nickname}</span>
            </div>
            <span class="font-mono font-extrabold text-base tabular-nums">{p.score} pts</span>
          </div>
        <% end %>
      </div>
    </section>
    """
  end

  attr :game, :map, required: true
  attr :player_id, :string, required: true

  def final(assigns) do
    can_rematch? = assigns.game.kind != :friends or assigns.player_id == assigns.game.host_id
    winners = Map.get(assigns.game, :winners, [])

    assigns =
      assigns
      |> assign(:can_rematch?, can_rematch?)
      |> assign(:winners, winners)

    ~H"""
    <div class="space-y-5">
      <section class="game-sheet overflow-hidden text-center">
        <div class="bg-[var(--game-surface-gold)] border-b-2 border-[var(--game-border)] px-6 py-7 space-y-3">
          <div class="text-6xl select-none">🏆</div>
          <h1 class="font-display text-3xl sm:text-4xl font-bold">
            {if @game.locale == "en", do: "Game over!", else: "¡Fin de la partida!"}
          </h1>

          <%= if length(@winners) == 1 do %>
            <% w = List.first(@winners) %>
            <p class="font-display text-xl font-bold text-[var(--game-cobalt)]">
              {w.avatar} {w.nickname} {if @game.locale == "en", do: "wins with", else: "gana con"} {w.score} pts
            </p>
          <% else %>
            <%= if length(@winners) > 1 do %>
              <p class="font-display text-xl font-bold text-[var(--game-cobalt)]">
                {if @game.locale == "en", do: "Tie for first:", else: "Empate en cabeza:"} {Enum.map_join(
                  @winners,
                  ", ",
                  &"#{&1.avatar} #{&1.nickname}"
                )} ({List.first(@winners).score} pts)
              </p>
            <% end %>
          <% end %>
        </div>

        <div class="p-5 flex flex-wrap items-center justify-center gap-3">
          <%= if @can_rematch? do %>
            <button
              id="play-again-btn"
              type="button"
              phx-click="play_again"
              class="game-btn game-btn-gold game-btn-lg"
            >
              <span>🔁</span>
              <span>{if @game.locale == "en", do: "Play again", else: "Jugar revancha"}</span>
            </button>
          <% else %>
            <div class="player-pill">
              <span class="loading loading-dots loading-xs text-[var(--game-cobalt)]"></span>
              <span>
                {if @game.locale == "en",
                  do: "Waiting for host for a rematch…",
                  else: "Esperando al anfitrión para revancha…"}
              </span>
            </div>
          <% end %>

          <.link navigate={~p"/"} class="game-btn game-btn-paper">
            {if @game.locale == "en", do: "Back to home", else: "Volver al inicio"}
          </.link>
        </div>
      </section>

      <.scoreboard game={@game} />

      <%!-- Round history breakdown --%>
      <div class="space-y-2.5">
        <h3 class="font-display text-lg font-bold px-1">
          {if @game.locale == "en", do: "Round breakdown", else: "Desglose por rondas"}
        </h3>
        <%= for round <- @game.history do %>
          <details class="game-sheet-sm p-4">
            <summary class="cursor-pointer font-display font-bold flex items-center justify-between gap-2 flex-wrap">
              <span class="inline-flex items-center gap-2">
                <span class="mini-tile size-7 text-sm">{round.letter}</span>
                <span>{if @game.locale == "en", do: "Round", else: "Ronda"} {round.number}</span>
              </span>
              <span class="font-mono text-xs font-bold text-[var(--game-muted)]">
                {Enum.map_join(@game.players, " · ", fn p ->
                  pts = get_in(round, [:result, :per_player, p.id]) || 0
                  "#{p.nickname} +#{pts}"
                end)}
              </span>
            </summary>

            <div class="mt-3 overflow-x-auto rounded-xl border border-[var(--game-border-soft)]">
              <table class="score-table text-xs">
                <thead>
                  <tr>
                    <th class="text-left">
                      {if @game.locale == "en", do: "Category", else: "Categoría"}
                    </th>
                    <%= for p <- @game.players do %>
                      <th class="text-left">{p.avatar} {p.nickname}</th>
                    <% end %>
                  </tr>
                </thead>
                <tbody>
                  <%= for cat <- round.categories do %>
                    <tr>
                      <td class="font-bold">{Category.label(cat, @game.locale)}</td>
                      <%= for p <- @game.players do %>
                        <% cell =
                          get_in(round, [:result, :per_cell, p.id, cat]) ||
                            %{word: "", valid: false, points: 0} %>
                        <td>
                          <span class={[not cell.valid && "line-through opacity-50"]}>
                            {if cell.word == "", do: "—", else: cell.word}
                          </span>
                          <span class={[
                            "ml-1.5 font-mono font-extrabold",
                            cell.points == 10 && "text-[var(--game-emerald)]",
                            cell.points == 5 && "text-[#b87e00]",
                            cell.points == 0 && "opacity-40"
                          ]}>
                            +{cell.points}
                          </span>
                        </td>
                      <% end %>
                    </tr>
                  <% end %>
                </tbody>
              </table>
            </div>
          </details>
        <% end %>
      </div>
    </div>
    """
  end
end
