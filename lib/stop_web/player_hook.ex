defmodule StopWeb.PlayerHook do
  @moduledoc """
  Sin login: identidad anónima por navegador.
  player_id, nickname, avatar y locale persistentes vía localStorage (connect_params)
  con fallback seguro.
  """
  import Phoenix.LiveView
  import Phoenix.Component

  @avatars ~w(🦊 🐼 🦁 🐸 🐵 🦄 🐝 🦋 🐙 🦖 🍕 ⚽️ 🎸 🚀 🌵 🔥 💧 ⭐️)

  def avatars, do: @avatars

  def on_mount(_name, _params, session, socket) do
    connect_params = get_connect_params(socket) || %{}

    player_id =
      non_empty(connect_params["player_id"]) || non_empty(session["player_id"]) || random_id()

    nickname =
      (connect_params["nickname"] || session["nickname"] || "")
      |> to_string()
      |> String.slice(0, 20)

    locale =
      case connect_params["locale"] || session["locale"] || "es" do
        "en" -> "en"
        _ -> "es"
      end

    avatar =
      case connect_params["avatar"] do
        a when is_binary(a) and a != "" -> a
        _ -> random_avatar()
      end

    last_room = non_empty(connect_params["last_room"])

    Gettext.put_locale(StopWeb.Gettext, locale)

    socket =
      socket
      |> assign(:player_id, player_id)
      |> assign(:nickname, nickname)
      |> assign(:locale, locale)
      |> assign(:avatar, avatar)
      |> assign(:last_room, last_room)

    {:cont, socket}
  end

  defp non_empty(v) when is_binary(v) and v != "", do: v
  defp non_empty(_), do: nil

  defp random_id, do: :crypto.strong_rand_bytes(8) |> Base.url_encode64(padding: false)
  defp random_avatar, do: Enum.random(@avatars)
end
