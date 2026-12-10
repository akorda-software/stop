defmodule Stop.Games.GameServerTest do
  use ExUnit.Case, async: true

  alias Stop.Games.{GameServer, Manager}

  test "full round lifecycle, deadline visibility, grace lock, override, and play again" do
    {:ok, code} =
      Manager.create_friends(
        locale: "es",
        categories: ["animal", "pais", "color"],
        max_rounds: 1,
        round_seconds: 60,
        host_id: "host1"
      )

    {:ok, lobby} = Manager.join(code, "host1", "Ana", "🦊")
    assert length(lobby.players) == 1
    assert {:error, :need_players} = GameServer.start_game(code, "host1")

    {:ok, lobby} = Manager.join(code, "guest1", "Luis", "🐼")
    assert length(lobby.players) == 2
    assert {:error, :only_host} = GameServer.start_game(code, "guest1")

    {:ok, playing} = GameServer.start_game(code, "host1")
    assert playing.status == :playing
    assert is_integer(playing.round.deadline)
    assert playing.round.deadline > System.system_time(:second)

    # Cannot stop with zero words
    assert {:error, :empty_answers} = GameServer.stop(code, "host1", %{})

    letter = playing.round.letter
    made_up_word = letter <> "zzz"

    # Host stops with a word
    {:ok, grace} = GameServer.stop(code, "host1", %{"animal" => made_up_word})
    assert grace.round.status == :grace
    assert grace.round.stopped_by == "host1"
    assert grace.round.deadline <= System.system_time(:second) + 10

    # Host is locked during grace, guest can still submit
    assert {:error, :locked} = GameServer.submit(code, "host1", %{"animal" => "Otro"})
    assert :ok = GameServer.submit(code, "guest1", %{"animal" => made_up_word})

    # Trigger grace timeout directly for deterministic test
    [{pid, _}] = Registry.lookup(Stop.Games.Registry, code)
    send(pid, :grace_timeout)
    _ = :sys.get_state(pid)

    {:ok, review} = GameServer.get(code)
    assert review.status == :review
    assert review.round.result.per_player["host1"] == 0

    # Host accepts host1's word -> 10 pts
    {:ok, review2} = GameServer.toggle_override(code, "host1", "host1", "animal")
    assert review2.round.result.per_player["host1"] == 10
    assert Enum.find(review2.players, &(&1.id == "host1")).score == 10

    # Host also accepts guest1's identical word -> both drop to 5 pts
    {:ok, review3} = GameServer.toggle_override(code, "host1", "guest1", "animal")
    assert review3.round.result.per_player["host1"] == 5
    assert review3.round.result.per_player["guest1"] == 5
    assert Enum.find(review3.players, &(&1.id == "host1")).score == 5

    # Advance to finished
    {:ok, finished} = GameServer.next_round(code, "host1")
    assert finished.status == :finished
    assert length(finished.winners) == 2

    # Play again resets scores and returns to lobby
    {:ok, rematch} = GameServer.play_again(code, "host1")
    assert rematch.status == :lobby
    assert rematch.history == []
    assert Enum.all?(rematch.players, &(&1.score == 0))
  end

  test "disconnecting host transfers host_id and empty room cleans up" do
    code = "TST" <> Integer.to_string(System.unique_integer([:positive]))

    pid =
      start_supervised!(
        {GameServer,
         [
           code: code,
           kind: :friends,
           locale: "es",
           categories: ["animal", "pais", "color"],
           host_id: "h1",
           empty_ttl_ms: 40
         ]}
      )

    ref = Process.monitor(pid)

    host_agent =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    guest_agent =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    {:ok, _} = GameServer.join(code, "h1", "Host", "🦊", host_agent)
    {:ok, _} = GameServer.join(code, "g1", "Guest", "🐼", guest_agent)

    send(host_agent, :stop)
    _ = :sys.get_state(pid)

    {:ok, after_host_left} = GameServer.get(code)
    assert after_host_left.host_id == "g1"
    refute Enum.find(after_host_left.players, &(&1.id == "h1")).connected

    send(guest_agent, :stop)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 500
  end

  test "all players disconnect then one reconnects becomes host, and reclaim cleans temp player" do
    {:ok, code} =
      Manager.create_friends(
        locale: "es",
        categories: ["animal", "pais", "color"],
        max_rounds: 2,
        round_seconds: 60,
        host_id: "h1"
      )

    [{pid, _}] = Registry.lookup(Stop.Games.Registry, code)

    a1 =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    a2 =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    {:ok, _} = GameServer.join(code, "h1", "Ana", "🦊", a1)
    {:ok, _} = GameServer.join(code, "g1", "Luis", "🐼", a2)
    {:ok, playing} = GameServer.start_game(code, "h1")
    letter = playing.round.letter
    assert :ok = GameServer.submit(code, "h1", %{"animal" => letter <> "ola"})

    # Both disconnect
    send(a1, :stop)
    send(a2, :stop)
    _ = :sys.get_state(pid)

    # h1 comes back from another device as temp_1 and reclaims h1
    a3 =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    {:ok, _} = GameServer.join(code, "temp_1", "Jugador", "🎸", a3)
    {:ok, reclaimed} = GameServer.reclaim(code, "temp_1", "h1", a3)

    # temp_1 was removed, h1 is connected & host, and answers are intact
    assert Enum.map(reclaimed.players, & &1.id) == ["h1", "g1"]
    assert reclaimed.host_id == "h1"
    assert Enum.find(reclaimed.players, &(&1.id == "h1")).connected
    assert get_in(reclaimed, [:round, :answers, "h1", "animal"]) == letter <> "ola"

    # Cannot reclaim an already-connected player
    assert {:error, :already_connected} = GameServer.reclaim(code, "other", "h1", self())

    send(a3, :stop)
  end

  test "cannot start lobby if second player already disconnected" do
    {:ok, code} =
      Manager.create_friends(
        locale: "es",
        categories: ["animal", "pais", "color"],
        host_id: "h1"
      )

    [{pid, _}] = Registry.lookup(Stop.Games.Registry, code)

    a1 =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    a2 =
      spawn(fn ->
        receive do
          :stop -> :ok
        end
      end)

    {:ok, _} = GameServer.join(code, "h1", "Ana", "🦊", a1)
    {:ok, _} = GameServer.join(code, "g1", "Luis", "🐼", a2)

    send(a2, :stop)
    _ = :sys.get_state(pid)

    assert {:error, :need_players} = GameServer.start_game(code, "h1")
    send(a1, :stop)
  end
end
