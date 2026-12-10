defmodule Stop.Games.Scoring do
  @moduledoc """
  Puntuación clásica Stop:
  - 10 pts palabra válida única
  - 5 pts palabra válida repetida por 2+ (agrupada por forma canónica)
  - 0 pts vacía, no empieza por letra o no está en diccionario

  Soporta `overrides` (`%{{player_id, cat_id} => true | false}`) para aceptar o
  rechazar manualmente palabras en salas de amigos durante la revisión.
  """

  alias Stop.Games.Dictionary

  def score_round(%{letter: letter, locale: locale, answers: answers} = args) do
    overrides = Map.get(args, :overrides, %{})
    categories = Map.get(args, :categories)

    # 1. validar cada palabra (exacta, plural/femenino o errata leve)
    validated =
      Map.new(answers, fn {pid, words} ->
        cats = categories || Map.keys(words)

        {pid,
         Map.new(cats, fn cat ->
           raw_word = Map.get(words, cat, "")
           cleaned = clean(raw_word)
           base = Dictionary.match(locale, cat, cleaned, letter)
           override = Map.get(overrides, {pid, cat})

           {cat, apply_override(base, override, cleaned, letter)}
         end)}
      end)

    # 2. contar repeticiones entre válidas usando la clave canónica
    counts =
      validated
      |> Enum.flat_map(fn {_pid, cats} ->
        Enum.flat_map(cats, fn {cat, %{valid: v, canonical_key: ck}} ->
          if v and ck != "", do: [{cat, ck}], else: []
        end)
      end)
      |> Enum.frequencies()

    # 3. puntos
    {per_player, per_cell} =
      validated
      |> Enum.map(fn {pid, cats} ->
        {cells, total} =
          Enum.map_reduce(cats, 0, fn {cat, entry}, acc ->
            pts =
              cond do
                not entry.valid -> 0
                Map.get(counts, {cat, entry.canonical_key}, 1) == 1 -> 10
                true -> 5
              end

            cell =
              entry
              |> Map.delete(:canonical_key)
              |> Map.put(:points, pts)

            {{cat, cell}, acc + pts}
          end)

        {{pid, total}, {pid, Map.new(cells)}}
      end)
      |> Enum.unzip()
      |> then(fn {totals, cells} -> {Map.new(totals), Map.new(cells)} end)

    %{per_player: per_player, per_cell: per_cell}
  end

  def can_override?(word, letter) when is_binary(word) do
    key = Dictionary.compact(word)
    String.length(key) >= 2 and Dictionary.starts_with_letter?(word, letter)
  end

  def can_override?(_, _), do: false

  defp apply_override(base, nil, cleaned, _letter) do
    case base do
      {:ok, %{kind: kind, key: key, display: display}} ->
        %{
          word: cleaned,
          valid: true,
          reason: if(kind == :fuzzy, do: :fuzzy, else: :ok),
          overridden: false,
          match_kind: kind,
          matched: display,
          canonical_key: key
        }

      {:error, reason} ->
        %{
          word: cleaned,
          valid: false,
          reason: reason,
          overridden: false,
          match_kind: nil,
          matched: nil,
          canonical_key: ""
        }
    end
  end

  defp apply_override(_base, true, cleaned, letter) do
    if can_override?(cleaned, letter) do
      %{
        word: cleaned,
        valid: true,
        reason: :manual_accept,
        overridden: true,
        match_kind: :manual,
        matched: nil,
        canonical_key: Dictionary.compact(cleaned)
      }
    else
      %{
        word: cleaned,
        valid: false,
        reason: :wrong_letter,
        overridden: false,
        match_kind: nil,
        matched: nil,
        canonical_key: ""
      }
    end
  end

  defp apply_override(_base, false, cleaned, _letter) do
    %{
      word: cleaned,
      valid: false,
      reason: :manual_reject,
      overridden: true,
      match_kind: nil,
      matched: nil,
      canonical_key: ""
    }
  end

  defp clean(nil), do: ""
  defp clean(w), do: w |> to_string() |> String.trim() |> String.slice(0, 40)
end
