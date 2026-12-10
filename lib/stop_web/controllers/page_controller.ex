defmodule StopWeb.PageController do
  use StopWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
