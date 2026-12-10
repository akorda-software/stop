defmodule Stop.Games.MatchmakingTest do
  use ExUnit.Case, async: false

  alias Phoenix.PubSub
  alias Stop.Games.{GameServer, Matchmaking}

  test "notifies waiting player via PubSub when matched and cleans up dead callers" do
    p1 = "mm_p1_#{System.unique_integer([:positive])}"
    p2 = "mm_p2_#{System.unique_integer([:positive])}"
    ghost = "mm_ghost_#{System.unique_integer([:positive])}"

    # Dead caller gets cleaned up automatically
    dead_pid =
      spawn(fn ->
        receive do
          :bye -> :ok
        end
      end)

    dead_ref = Process.monitor(dead_pid)
    assert {:waiting, _} = Matchmaking.enqueue("en", ghost, "Ghost", "🦊", dead_pid)
    send(dead_pid, :bye)
    assert_receive {:DOWN, ^dead_ref, :process, ^dead_pid, :normal}
    _ = :sys.get_state(Matchmaking)
    assert Matchmaking.status("en").waiting == 0

    # Player 1 waits and subscribes
    PubSub.subscribe(Stop.PubSub, Matchmaking.player_topic(p1))
    assert {:waiting, 1} = Matchmaking.enqueue("en", p1, "Alice", "🦊", self())

    # Player 2 joins -> both match immediately
    assert {:matched, code} = Matchmaking.enqueue("en", p2, "Bob", "🐼", self())
    assert_receive {:match_found, ^code}, 500

    {:ok, game} = GameServer.get(code)
    assert game.status == :playing
    assert game.locale == "en"
    assert Enum.map(game.players, & &1.id) |> Enum.sort() == Enum.sort([p1, p2])
  end
end
