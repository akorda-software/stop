defmodule Stop.Games.Manager do
  @moduledoc """
  Crea y localiza partidas. Códigos de 6 letras (sin confusos).
  """
  alias Stop.Games.{Category, GameServer}

  @code_alphabet ~w(A B C D E F G H J K L M N P Q R S T U V W X Y Z)

  def create_friends(opts) do
    locale = normalize_locale(Keyword.get(opts, :locale, "es"))
    categories = Keyword.get(opts, :categories, Category.random())

    unless Category.valid_ids?(categories) do
      {:error, :bad_categories}
    else
      code = unique_code()

      args = [
        code: code,
        kind: :friends,
        locale: locale,
        categories: categories,
        max_rounds: clamp(Keyword.get(opts, :max_rounds, 5), 1, 10),
        round_seconds: clamp(Keyword.get(opts, :round_seconds, 60), 20, 180),
        host_id: Keyword.get(opts, :host_id)
      ]

      case DynamicSupervisor.start_child(Stop.Games.Supervisor, {GameServer, args}) do
        {:ok, _} -> {:ok, code}
        err -> err
      end
    end
  end

  def create_random(opts \\ []) do
    locale = normalize_locale(Keyword.get(opts, :locale, "es"))
    code = unique_code()

    args = [
      code: code,
      kind: :random,
      locale: locale,
      categories: Category.random(10),
      max_rounds: 5,
      round_seconds: 60,
      host_id: nil
    ]

    case DynamicSupervisor.start_child(Stop.Games.Supervisor, {GameServer, args}) do
      {:ok, _} -> {:ok, code}
      err -> err
    end
  end

  def get(code), do: GameServer.get(normalize_code(code))

  def join(code, player_id, nickname, avatar, monitor_pid \\ nil) do
    GameServer.join(normalize_code(code), player_id, nickname, avatar, monitor_pid)
  end

  defp unique_code do
    Stream.repeatedly(&random_code/0)
    |> Enum.find(&available?/1)
  end

  defp random_code do
    1..6 |> Enum.map(fn _ -> Enum.random(@code_alphabet) end) |> Enum.join()
  end

  defp available?(code) do
    Registry.lookup(Stop.Games.Registry, code) == []
  end

  def normalize_code(code) do
    code |> to_string() |> String.trim() |> String.upcase()
  end

  defp normalize_locale("en"), do: "en"
  defp normalize_locale(_), do: "es"

  defp clamp(v, min, max) when is_integer(v), do: v |> max(min) |> min(max)
  defp clamp(_, min, _), do: min
end
