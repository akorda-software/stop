defmodule StopWeb.StopLiveTest do
  use StopWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Stop.Games.{GameServer, Manager}

  defp conn_with_player(conn, id, nick, locale \\ "es") do
    put_connect_params(conn, %{
      "player_id" => id,
      "nickname" => nick,
      "avatar" => "🦊",
      "locale" => locale
    })
  end

  test "home page creates a room preserving freshly typed nick/avatar and no ghost players", %{
    conn: conn
  } do
    # Brand-new player with empty initial nickname in connect_params
    conn = conn_with_player(conn, "host_lv_1", "", "es")
    {:ok, view, _html} = live(conn, ~p"/")

    assert has_element?(view, "#home-root")
    assert has_element?(view, "#create-room")

    # Switch to EN and back to ES
    view |> element("#locale-en") |> render_click()
    assert render(view) =~ "Create a friends room"
    view |> element("#locale-es") |> render_click()

    # Type nickname and cycle avatar
    view |> form("#nick-form", nickname: "Maria") |> render_change()
    view |> element("#avatar-btn") |> render_click()

    # Create room -> redirects to /sala/:code
    {:error, {:live_redirect, %{to: path}}} = view |> element("#create-room") |> render_click()
    assert "/sala/" <> code = path

    # Static GET must NOT add a ghost player
    _ = get(build_conn(), path)
    {:ok, after_static} = Manager.get(code)
    assert length(after_static.players) == 1

    # Connected mount even with empty connect_params["nickname"] preserves Maria + new avatar
    {:ok, room_view, _html} = live(conn_with_player(build_conn(), "host_lv_1", ""), path)
    assert has_element?(room_view, "#room-#{code}")
    {:ok, after_connect} = Manager.get(code)
    assert length(after_connect.players) == 1
    assert hd(after_connect.players).nickname == "Maria"
    assert hd(after_connect.players).avatar == "🐼"
  end

  test "two players play a full round, timer works, and next round clears inputs", %{conn: _conn} do
    {:ok, code} =
      Manager.create_friends(
        locale: "es",
        categories: ["animal", "pais", "color"],
        max_rounds: 2,
        round_seconds: 60,
        host_id: "p_host"
      )

    {:ok, v1, _} = live(conn_with_player(build_conn(), "p_host", "Ana"), ~p"/sala/#{code}")
    {:ok, v2, _} = live(conn_with_player(build_conn(), "p_guest", "Luis"), ~p"/sala/#{code}")

    # Host starts game
    v1 |> element("#start-game") |> render_click()

    assert has_element?(v1, "#round-letter")
    assert has_element?(v2, "#round-letter")

    # Timer must show positive remaining time (not 0s!)
    timer_text = v1 |> element("#round-timer") |> render()
    refute timer_text =~ ">0s<"

    {:ok, game} = GameServer.get(code)
    letter = game.round.letter

    # Both enter words
    v1
    |> form("#words-form-r1", words: %{"animal" => letter <> "ola"})
    |> render_change()

    v2
    |> form("#words-form-r1", words: %{"animal" => letter <> "oso"})
    |> render_change()

    # Host presses STOP
    v1 |> element("#stop-btn") |> render_click()
    assert has_element?(v1, "#grace-banner")
    assert has_element?(v2, "#grace-banner")

    # Finish round
    [{pid, _}] = Registry.lookup(Stop.Games.Registry, code)
    send(pid, :grace_timeout)
    _ = :sys.get_state(pid)

    assert has_element?(v1, "#round-table")
    assert has_element?(v2, "#round-table")

    # Host advances to Round 2 -> BOTH players get cleared inputs on new form id
    v1 |> element("#next-round") |> render_click()
    assert has_element?(v1, "#words-form-r2")
    assert has_element?(v2, "#words-form-r2")
    refute render(v2) =~ letter <> "oso"
  end

  test "random matchmaking navigates both waiting and joining players into the same room" do
    {:ok, v1, _} = live(conn_with_player(build_conn(), "rnd_1", "Uno", "es"), ~p"/")
    {:ok, v2, _} = live(conn_with_player(build_conn(), "rnd_2", "Dos", "es"), ~p"/")

    v1 |> element("#quick-play") |> render_click()
    assert has_element?(v1, "#leave-queue")

    {:error, {:live_redirect, %{to: path2}}} = v2 |> element("#quick-play") |> render_click()
    assert_redirect(v1, path2)
  end

  test "disconnected player can rejoin via home banner or reclaim seat from another device" do
    {:ok, code} =
      Manager.create_friends(
        locale: "es",
        categories: ["animal", "pais", "color"],
        max_rounds: 2,
        round_seconds: 60,
        host_id: "p_orig"
      )

    {:ok, v1, _} = live(conn_with_player(build_conn(), "p_orig", "LA CALLE"), ~p"/sala/#{code}")
    {:ok, v2, _} = live(conn_with_player(build_conn(), "p_peer", "Rival"), ~p"/sala/#{code}")

    v1 |> element("#start-game") |> render_click()
    {:ok, game} = GameServer.get(code)
    letter = game.round.letter

    v1 |> form("#words-form-r1", words: %{"animal" => letter <> "ato"}) |> render_change()

    # Player 1 disconnects (closes tab)
    GenServer.stop(v1.pid)
    [{gs_pid, _}] = Registry.lookup(Stop.Games.Registry, code)
    _ = :sys.get_state(gs_pid)

    # 1) Same device returning to Home sees the Rejoin banner
    home_conn =
      put_connect_params(build_conn(), %{
        "player_id" => "p_orig",
        "nickname" => "LA CALLE",
        "avatar" => "🦊",
        "locale" => "es",
        "last_room" => code
      })

    {:ok, home_view, _} = live(home_conn, ~p"/")
    assert has_element?(home_view, "#rejoin-banner")
    assert has_element?(home_view, "#rejoin-btn")

    # 2) Different device (new player_id) entering room sees Reclaim banner and restores user + words
    {:ok, v_other, _} =
      live(conn_with_player(build_conn(), "p_new_phone", "Jugador"), ~p"/sala/#{code}")

    assert has_element?(v_other, "#reclaim-banner")
    assert has_element?(v_other, "#reclaim-p_orig")

    v_other |> element("#reclaim-p_orig") |> render_click()

    refute has_element?(v_other, "#reclaim-banner")
    assert render(v_other) =~ "LA CALLE"
    assert render(v_other) =~ letter <> "ato"

    {:ok, after_reclaim} = GameServer.get(code)
    assert Enum.map(after_reclaim.players, & &1.id) == ["p_orig", "p_peer"]
    assert has_element?(v2, "#room-#{code}")
  end
end
