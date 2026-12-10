defmodule StopWeb.PageControllerTest do
  use StopWeb.ConnCase

  test "GET / muestra el juego STOP", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "STOP!"
  end
end
