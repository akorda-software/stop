defmodule Stop.Games.GameServer do
  @moduledoc """
  Partida Stop en memoria. Un GenServer por partida.
  Sin DB. Estado completo en RAM, broadcast por PubSub.
  """
  use GenServer, restart: :temporary

  alias Stop.Games.{Category, Scoring}

  @letters_es ~w(A B C D E F G H I J L M N O P R S T U V Z)
  @letters_en ~w(A B C D E F G H I J L M N O P R S T U V W)

  @empty_ttl_ms 10 * 60 * 1000
  @max_idle_ms 2 * 60 * 60 * 1000
  @max_players 16

  # Public API

  def start_link(opts) do
    code = Keyword.fetch!(opts, :code)
    GenServer.start_link(__MODULE__, opts, name: via(code))
  end

  def via(code), do: {:via, Registry, {Stop.Games.Registry, code}}

  def get(code) do
    call(code, :get)
  end

  def join(code, player_id, nickname, avatar, monitor_pid \\ nil) do
    call(code, {:join, player_id, nickname, avatar, monitor_pid})
  end

  def leave(code, player_id) do
    case Registry.lookup(Stop.Games.Registry, code) do
      [{pid, _}] -> GenServer.call(pid, {:leave, player_id})
      [] -> :ok
    end
  end

  def start_game(code, player_id) do
    call(code, {:start_game, player_id})
  end

  def submit(code, player_id, words) do
    call(code, {:submit, player_id, words})
  end

  def stop(code, player_id, words \\ nil) do
    call(code, {:stop, player_id, words})
  end

  def next_round(code, player_id) do
    call(code, {:next_round, player_id})
  end

  def toggle_override(code, player_id, target_player_id, category_id) do
    call(code, {:toggle_override, player_id, target_player_id, category_id})
  end

  def play_again(code, player_id) do
    call(code, {:play_again, player_id})
  end

  def reclaim(code, temp_player_id, target_player_id, monitor_pid \\ nil) do
    call(code, {:reclaim, temp_player_id, target_player_id, monitor_pid})
  end

  defp call(code, msg) do
    case Registry.lookup(Stop.Games.Registry, code) do
      [{pid, _}] -> GenServer.call(pid, msg)
      [] -> {:error, :not_found}
    end
  end

  def topic(code), do: "game:#{code}"

  # Server

  @impl true
  def init(opts) do
    code = Keyword.fetch!(opts, :code)
    empty_ttl_ms = Keyword.get(opts, :empty_ttl_ms, @empty_ttl_ms)
    max_idle_ms = Keyword.get(opts, :max_idle_ms, @max_idle_ms)

    state = %{
      code: code,
      kind: Keyword.get(opts, :kind, :friends),
      locale: Keyword.get(opts, :locale, "es"),
      categories: Keyword.get(opts, :categories, Category.random()),
      max_rounds: Keyword.get(opts, :max_rounds, 5),
      round_seconds: Keyword.get(opts, :round_seconds, 60),
      grace_seconds: Keyword.get(opts, :grace_seconds, 10),
      host_id: Keyword.get(opts, :host_id),
      players: %{},
      player_order: [],
      monitors: %{},
      connections: %{},
      status: :lobby,
      round_number: 0,
      round: nil,
      history: [],
      used_letters: [],
      timer_ref: nil,
      grace_ref: nil,
      empty_ref: nil,
      idle_ref: nil,
      empty_ttl_ms: empty_ttl_ms,
      max_idle_ms: max_idle_ms,
      created_at: System.system_time(:second)
    }

    state = state |> schedule_empty_cleanup() |> touch_idle()
    {:ok, state}
  end

  @impl true
  def handle_call(:get, _from, state), do: {:reply, {:ok, public(state)}, state}

  def handle_call({:join, pid, nickname, avatar, monitor_pid}, _from, state) do
    existing = Map.get(state.players, pid)

    if is_nil(existing) and map_size(state.players) >= @max_players do
      {:reply, {:error, :room_full}, state}
    else
      default_nick = if state.locale == "en", do: "Player", else: "Jugador"
      nickname = nickname |> to_string() |> String.trim() |> String.slice(0, 20)
      nickname = if nickname == "", do: default_nick, else: nickname

      existing_map = existing || %{}

      players =
        Map.put(state.players, pid, %{
          id: pid,
          nickname: nickname,
          avatar: avatar || Map.get(existing_map, :avatar) || random_avatar(),
          score: Map.get(existing_map, :score, 0),
          connected: true
        })

      order =
        if pid in state.player_order, do: state.player_order, else: state.player_order ++ [pid]

      host_id = ensure_connected_host(state.kind, state.host_id, players, pid)

      state =
        %{state | players: players, player_order: order, host_id: host_id}
        |> maybe_monitor(pid, monitor_pid)
        |> cancel_empty_cleanup()
        |> touch_idle()

      broadcast(state)
      {:reply, {:ok, public(state)}, state}
    end
  end

  def handle_call({:reclaim, temp_pid, target_pid, monitor_pid}, _from, state) do
    case Map.get(state.players, target_pid) do
      nil ->
        {:reply, {:error, :not_found}, state}

      %{connected: true} ->
        {:reply, {:error, :already_connected}, state}

      target when temp_pid != target_pid ->
        state = drop_player_monitors(state, temp_pid)

        {players, order, round} =
          maybe_remove_temp_player(state.players, state.player_order, state.round, temp_pid)

        players = Map.put(players, target_pid, %{target | connected: true})
        host_id = ensure_connected_host(state.kind, state.host_id, players, target_pid)

        state =
          %{state | players: players, player_order: order, round: round, host_id: host_id}
          |> maybe_monitor(target_pid, monitor_pid)
          |> cancel_empty_cleanup()
          |> touch_idle()

        broadcast(state)
        {:reply, {:ok, public(state)}, state}

      _ ->
        {:reply, {:ok, public(state)}, state}
    end
  end

  def handle_call({:leave, pid}, _from, state) do
    state = mark_disconnected(state, pid)
    broadcast(state)
    {:reply, :ok, state}
  end

  def handle_call({:start_game, _pid}, _from, %{status: s} = state) when s != :lobby do
    {:reply, {:error, :already_started}, state}
  end

  def handle_call({:start_game, pid}, _from, state) do
    cond do
      state.kind == :friends and pid != state.host_id ->
        {:reply, {:error, :only_host}, state}

      connected_count(state.players) < 2 ->
        {:reply, {:error, :need_players}, state}

      true ->
        # En lobby, descartamos jugadores desconectados que abandonaron antes de empezar
        {players, order} = prune_disconnected(state.players, state.player_order)

        state =
          %{
            state
            | players: players,
              player_order: order,
              status: :playing,
              round_number: 0,
              history: []
          }
          |> start_round()
          |> touch_idle()

        broadcast(state)
        {:reply, {:ok, public(state)}, state}
    end
  end

  def handle_call({:submit, pid, words}, _from, state) do
    case state.round do
      %{status: :playing} = round ->
        answers = Map.put(round.answers, pid, sanitize_words(words, state.categories))
        state = %{state | round: %{round | answers: answers}} |> touch_idle()
        {:reply, :ok, state}

      %{status: :grace, stopped_by: stopper} = round when stopper != pid ->
        answers = Map.put(round.answers, pid, sanitize_words(words, state.categories))
        state = %{state | round: %{round | answers: answers}} |> touch_idle()
        {:reply, :ok, state}

      %{status: :grace, stopped_by: ^pid} ->
        # Quien pulsó STOP ya fijó sus respuestas
        {:reply, {:error, :locked}, state}

      _ ->
        {:reply, {:error, :no_round}, state}
    end
  end

  def handle_call({:stop, pid, words}, _from, state) do
    case state.round do
      %{status: :playing} = round ->
        answers =
          if is_map(words) do
            Map.put(round.answers, pid, sanitize_words(words, state.categories))
          else
            round.answers
          end

        player_words = Map.get(answers, pid, %{})
        has_any_word? = Enum.any?(Map.values(player_words), &(String.trim(&1) != ""))

        if not has_any_word? do
          {:reply, {:error, :empty_answers}, state}
        else
          now = System.system_time(:second)
          grace_deadline = min(round.deadline, now + state.grace_seconds)
          remaining_ms = max(1, grace_deadline - now) * 1000

          round = %{
            round
            | status: :grace,
              stopped_by: pid,
              answers: answers,
              deadline: grace_deadline
          }

          cancel_timer(state.grace_ref)
          grace_ref = Process.send_after(self(), :grace_timeout, remaining_ms)

          state =
            %{state | round: round, grace_ref: grace_ref}
            |> touch_idle()

          broadcast(state)
          {:reply, {:ok, public(state)}, state}
        end

      _ ->
        {:reply, {:error, :no_round}, state}
    end
  end

  def handle_call({:toggle_override, pid, target_pid, category_id}, _from, state) do
    cond do
      state.status != :review or is_nil(state.round) ->
        {:reply, {:error, :not_review}, state}

      state.kind != :friends or pid != state.host_id ->
        {:reply, {:error, :only_host}, state}

      category_id not in state.round.categories ->
        {:reply, {:error, :invalid_category}, state}

      true ->
        round = state.round
        word = get_in(round.answers, [target_pid, category_id]) || ""

        if not Scoring.can_override?(word, round.letter) do
          {:reply, {:error, :cannot_override}, state}
        else
          overrides = Map.get(round, :overrides, %{})
          current_cell = get_in(round, [:result, :per_cell, target_pid, category_id])
          current_valid = (current_cell && current_cell.valid) || false
          desired = not current_valid

          base_valid =
            Stop.Games.Dictionary.valid?(state.locale, category_id, word, round.letter)

          new_overrides =
            if desired == base_valid do
              Map.delete(overrides, {target_pid, category_id})
            else
              Map.put(overrides, {target_pid, category_id}, desired)
            end

          scoring =
            Scoring.score_round(%{
              letter: round.letter,
              locale: state.locale,
              categories: round.categories,
              answers: round.answers,
              overrides: new_overrides
            })

          updated_round = %{round | overrides: new_overrides, result: scoring}

          history =
            case List.pop_at(state.history, -1) do
              {nil, []} -> [updated_round]
              {_last, rest} -> rest ++ [updated_round]
            end

          players = recompute_scores(state.players, history)

          state =
            %{state | round: updated_round, history: history, players: players}
            |> touch_idle()

          broadcast(state)
          {:reply, {:ok, public(state)}, state}
        end
    end
  end

  def handle_call({:next_round, pid}, _from, state) do
    cond do
      state.status != :review ->
        {:reply, {:error, :not_review}, state}

      state.kind == :friends and pid != state.host_id ->
        {:reply, {:error, :only_host}, state}

      true ->
        state =
          if state.round_number >= state.max_rounds do
            %{state | status: :finished}
          else
            start_round(state)
          end
          |> touch_idle()

        broadcast(state)
        {:reply, {:ok, public(state)}, state}
    end
  end

  def handle_call({:play_again, pid}, _from, state) do
    cond do
      state.status != :finished ->
        {:reply, {:error, :not_finished}, state}

      state.kind == :friends and pid != state.host_id ->
        {:reply, {:error, :only_host}, state}

      true ->
        {connected_players, order} = prune_disconnected(state.players, state.player_order)

        players =
          Map.new(connected_players, fn {id, p} -> {id, %{p | score: 0}} end)

        categories =
          if state.kind == :random, do: Category.random(10), else: state.categories

        state =
          %{
            state
            | players: players,
              player_order: order,
              categories: categories,
              status: :lobby,
              round_number: 0,
              round: nil,
              history: [],
              used_letters: []
          }
          |> touch_idle()

        state =
          if state.kind == :random and connected_count(players) >= 2 do
            start_round(state)
          else
            state
          end

        broadcast(state)
        {:reply, {:ok, public(state)}, state}
    end
  end

  @impl true
  def handle_info(:round_timeout, %{status: :playing} = state) do
    state = finish_round(state)
    broadcast(state)
    {:noreply, state}
  end

  def handle_info(:round_timeout, state), do: {:noreply, state}

  def handle_info(:grace_timeout, %{status: :playing} = state) do
    state = finish_round(state)
    broadcast(state)
    {:noreply, state}
  end

  def handle_info(:grace_timeout, state), do: {:noreply, state}

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {nil, _} ->
        {:noreply, state}

      {player_id, monitors} ->
        refs =
          state.connections
          |> Map.get(player_id, MapSet.new())
          |> MapSet.delete(ref)

        connections =
          if MapSet.size(refs) == 0 do
            Map.delete(state.connections, player_id)
          else
            Map.put(state.connections, player_id, refs)
          end

        state = %{state | monitors: monitors, connections: connections}

        state =
          if MapSet.size(refs) == 0 do
            s = mark_disconnected(state, player_id)
            broadcast(s)
            s
          else
            state
          end

        {:noreply, state}
    end
  end

  def handle_info(:cleanup_if_empty, state) do
    if any_connected?(state) do
      {:noreply, %{state | empty_ref: nil}}
    else
      {:stop, :normal, state}
    end
  end

  def handle_info(:idle_timeout, state) do
    {:stop, :normal, state}
  end

  # Internals

  defp maybe_monitor(state, _player_id, nil), do: state

  defp maybe_monitor(state, player_id, pid) when is_pid(pid) do
    ref = Process.monitor(pid)
    monitors = Map.put(state.monitors, ref, player_id)
    refs = state.connections |> Map.get(player_id, MapSet.new()) |> MapSet.put(ref)
    connections = Map.put(state.connections, player_id, refs)
    %{state | monitors: monitors, connections: connections}
  end

  defp mark_disconnected(state, pid) do
    players =
      case Map.get(state.players, pid) do
        nil -> state.players
        p -> Map.put(state.players, pid, %{p | connected: false})
      end

    state = %{state | players: players}
    state = maybe_transfer_host(state, pid)

    if any_connected?(state) do
      state
    else
      schedule_empty_cleanup(state)
    end
  end

  defp maybe_transfer_host(%{kind: :friends, host_id: pid} = state, pid) do
    next_host =
      Enum.find(state.player_order, fn id ->
        id != pid and match?(%{connected: true}, Map.get(state.players, id))
      end)

    if next_host, do: %{state | host_id: next_host}, else: state
  end

  defp maybe_transfer_host(state, _pid), do: state

  defp any_connected?(state) do
    connected_count(state.players) > 0
  end

  defp connected_count(players) do
    Enum.count(Map.values(players), & &1.connected)
  end

  defp prune_disconnected(players, order) do
    kept = Map.filter(players, fn {_id, p} -> p.connected end)
    kept_order = Enum.filter(order, &Map.has_key?(kept, &1))
    {kept, kept_order}
  end

  defp ensure_connected_host(:friends, current_host, players, fallback_pid) do
    if current_host && match?(%{connected: true}, Map.get(players, current_host)) do
      current_host
    else
      fallback_pid
    end
  end

  defp ensure_connected_host(_kind, current_host, _players, _fallback_pid), do: current_host

  defp drop_player_monitors(state, player_id) do
    case Map.pop(state.connections, player_id) do
      {nil, _} ->
        state

      {refs, connections} ->
        monitors =
          Enum.reduce(refs, state.monitors, fn ref, acc ->
            Process.demonitor(ref, [:flush])
            Map.delete(acc, ref)
          end)

        %{state | monitors: monitors, connections: connections}
    end
  end

  defp maybe_remove_temp_player(players, order, round, temp_pid) do
    case Map.get(players, temp_pid) do
      %{score: 0} ->
        has_answers? =
          case round do
            %{answers: answers} ->
              answers
              |> Map.get(temp_pid, %{})
              |> Map.values()
              |> Enum.any?(&(String.trim(to_string(&1)) != ""))

            _ ->
              false
          end

        if has_answers? do
          {Map.update!(players, temp_pid, &%{&1 | connected: false}), order, round}
        else
          round =
            case round do
              %{answers: answers} = r -> %{r | answers: Map.delete(answers, temp_pid)}
              other -> other
            end

          {Map.delete(players, temp_pid), List.delete(order, temp_pid), round}
        end

      nil ->
        {players, order, round}

      _ ->
        {Map.update!(players, temp_pid, &%{&1 | connected: false}), order, round}
    end
  end

  defp schedule_empty_cleanup(state) do
    cancel_timer(state.empty_ref)
    ref = Process.send_after(self(), :cleanup_if_empty, state.empty_ttl_ms)
    %{state | empty_ref: ref}
  end

  defp cancel_empty_cleanup(state) do
    cancel_timer(state.empty_ref)
    %{state | empty_ref: nil}
  end

  defp touch_idle(state) do
    cancel_timer(state.idle_ref)
    ref = Process.send_after(self(), :idle_timeout, state.max_idle_ms)
    %{state | idle_ref: ref}
  end

  defp start_round(state) do
    letter = pick_letter(state)
    number = state.round_number + 1

    round = %{
      number: number,
      letter: letter,
      locale: state.locale,
      categories: state.categories,
      status: :playing,
      stopped_by: nil,
      answers: %{},
      overrides: %{},
      result: nil,
      deadline: System.system_time(:second) + state.round_seconds
    }

    cancel_timer(state.timer_ref)
    cancel_timer(state.grace_ref)
    timer_ref = Process.send_after(self(), :round_timeout, state.round_seconds * 1000)

    %{
      state
      | round: round,
        round_number: number,
        status: :playing,
        timer_ref: timer_ref,
        grace_ref: nil,
        used_letters: [letter | state.used_letters]
    }
  end

  defp finish_round(%{round: nil} = state), do: state

  defp finish_round(state) do
    cancel_timer(state.timer_ref)
    cancel_timer(state.grace_ref)

    round = %{state.round | status: :done}

    answers =
      Enum.reduce(state.players, round.answers, fn {pid, _}, acc ->
        Map.put_new(acc, pid, %{})
      end)

    round = %{round | answers: answers}

    scoring =
      Scoring.score_round(%{
        letter: round.letter,
        locale: state.locale,
        categories: round.categories,
        answers: answers,
        overrides: Map.get(round, :overrides, %{})
      })

    round = Map.put(round, :result, scoring)
    history = state.history ++ [round]
    players = recompute_scores(state.players, history)

    %{
      state
      | round: round,
        players: players,
        history: history,
        status: :review,
        timer_ref: nil,
        grace_ref: nil
    }
  end

  defp recompute_scores(players, history) do
    totals =
      Enum.reduce(history, %{}, fn r, acc ->
        per_player = get_in(r, [:result, :per_player]) || %{}

        Enum.reduce(per_player, acc, fn {pid, pts}, acc2 ->
          Map.update(acc2, pid, pts, &(&1 + pts))
        end)
      end)

    Map.new(players, fn {pid, p} ->
      {pid, %{p | score: Map.get(totals, pid, 0)}}
    end)
  end

  defp pick_letter(state) do
    pool = if state.locale == "en", do: @letters_en, else: @letters_es
    available = pool -- state.used_letters
    pool2 = if available == [], do: pool, else: available
    Enum.random(pool2)
  end

  defp sanitize_words(words, categories) when is_map(words) do
    Map.new(categories, fn cat ->
      {cat, words |> Map.get(cat, "") |> to_string() |> String.trim() |> String.slice(0, 40)}
    end)
  end

  defp sanitize_words(_, _), do: %{}

  defp public(state) do
    ordered_players =
      state.player_order
      |> Enum.map(&Map.get(state.players, &1))
      |> Enum.reject(&is_nil/1)

    winners = compute_winners(state)

    %{
      code: state.code,
      kind: state.kind,
      locale: state.locale,
      categories: state.categories,
      max_rounds: state.max_rounds,
      round_seconds: state.round_seconds,
      grace_seconds: state.grace_seconds,
      host_id: state.host_id,
      players: ordered_players,
      status: state.status,
      round_number: state.round_number,
      round: state.round,
      history: state.history,
      winner: List.first(winners),
      winners: winners
    }
  end

  defp compute_winners(%{status: s, players: players}) when s in [:review, :finished] do
    list = Map.values(players)

    case list do
      [] ->
        []

      _ ->
        max_score = list |> Enum.map(& &1.score) |> Enum.max()
        Enum.filter(list, &(&1.score == max_score))
    end
  end

  defp compute_winners(_), do: []

  defp broadcast(state) do
    Phoenix.PubSub.broadcast(Stop.PubSub, topic(state.code), {:game_updated, public(state)})
  end

  defp cancel_timer(nil), do: :ok
  defp cancel_timer(ref), do: Process.cancel_timer(ref)

  defp random_avatar do
    Enum.random(~w(🦊 🐼 🦁 🐸 🐵 🦄 🐝 🦋 🐙 🦖 🍕 ⚽️ 🎸 🚀 🌵 🔥 💧 ⭐️))
  end
end
