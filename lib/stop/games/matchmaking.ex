defmodule Stop.Games.Matchmaking do
  @moduledoc """
  Cola de partidas aleatorias. Junta jugadores del mismo idioma.
  Mín 2 para arrancar, máx 8 por partida. Monitoriza los procesos en cola
  para limpiar automáticamente desconexiones y avisa por PubSub al emparejar.
  """
  use GenServer

  alias Stop.Games.{GameServer, Manager}

  @max_players 8

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, %{queues: %{"es" => [], "en" => []}, monitors: %{}},
      name: __MODULE__
    )
  end

  def player_topic(player_id), do: "matchmaking:player:#{player_id}"
  def queue_topic(locale), do: "matchmaking:queue:#{normalize(locale)}"

  def enqueue(locale, player_id, nickname, avatar, caller_pid \\ self()) do
    GenServer.call(
      __MODULE__,
      {:enqueue, normalize(locale), player_id, nickname, avatar, caller_pid}
    )
  end

  def leave(locale, player_id) do
    GenServer.cast(__MODULE__, {:leave, normalize(locale), player_id})
  end

  def status(locale) do
    GenServer.call(__MODULE__, {:status, normalize(locale)})
  end

  @impl true
  def init(state), do: {:ok, state}

  @impl true
  def handle_call({:enqueue, locale, pid, nick, avatar, caller_pid}, _from, state) do
    # Limpiar posibles entradas previas del mismo jugador en cualquier idioma
    state = remove_player(state, pid)

    queue = Map.get(state.queues, locale, [])

    {mon_ref, monitors} =
      if is_pid(caller_pid) do
        ref = Process.monitor(caller_pid)
        {ref, Map.put(state.monitors, ref, {locale, pid})}
      else
        {nil, state.monitors}
      end

    entry = %{
      player_id: pid,
      nickname: nick,
      avatar: avatar,
      monitor_ref: mon_ref,
      enqueued_at: System.monotonic_time(:millisecond)
    }

    queue = queue ++ [entry]
    state = %{state | queues: Map.put(state.queues, locale, queue), monitors: monitors}

    if length(queue) >= 2 do
      {members, rest} = Enum.split(queue, @max_players)
      {:ok, code} = Manager.create_random(locale: locale)

      monitors =
        Enum.reduce(members, state.monitors, fn m, acc ->
          if m.monitor_ref, do: Process.demonitor(m.monitor_ref, [:flush])
          Map.delete(acc, m.monitor_ref)
        end)

      for m <- members do
        Manager.join(code, m.player_id, m.nickname, m.avatar)
      end

      [first | _] = members
      GameServer.start_game(code, first.player_id)

      # Notificar a todos los jugadores emparejados (incluido el que estaba esperando)
      for m <- members do
        Phoenix.PubSub.broadcast(Stop.PubSub, player_topic(m.player_id), {:match_found, code})
      end

      state = %{state | queues: Map.put(state.queues, locale, rest), monitors: monitors}
      broadcast_queue(locale, length(rest))
      {:reply, {:matched, code}, state}
    else
      broadcast_queue(locale, length(queue))
      {:reply, {:waiting, length(queue)}, state}
    end
  end

  def handle_call({:status, locale}, _from, state) do
    {:reply, %{waiting: length(Map.get(state.queues, locale, []))}, state}
  end

  @impl true
  def handle_cast({:leave, _locale, pid}, state) do
    {:noreply, remove_player(state, pid)}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {nil, _} ->
        {:noreply, state}

      {{locale, player_id}, monitors} ->
        queue =
          state.queues
          |> Map.get(locale, [])
          |> Enum.reject(&(&1.player_id == player_id))

        broadcast_queue(locale, length(queue))

        {:noreply, %{state | queues: Map.put(state.queues, locale, queue), monitors: monitors}}
    end
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp remove_player(state, player_id) do
    Enum.reduce(Map.keys(state.queues), state, fn locale, acc ->
      queue = Map.get(acc.queues, locale, [])
      {removed, kept} = Enum.split_with(queue, &(&1.player_id == player_id))

      if removed == [] do
        acc
      else
        monitors =
          Enum.reduce(removed, acc.monitors, fn entry, mon_acc ->
            if entry.monitor_ref, do: Process.demonitor(entry.monitor_ref, [:flush])
            Map.delete(mon_acc, entry.monitor_ref)
          end)

        broadcast_queue(locale, length(kept))
        %{acc | queues: Map.put(acc.queues, locale, kept), monitors: monitors}
      end
    end)
  end

  defp broadcast_queue(locale, count) do
    Phoenix.PubSub.broadcast(Stop.PubSub, queue_topic(locale), {:queue_updated, count})
  end

  defp normalize("en"), do: "en"
  defp normalize(_), do: "es"
end
