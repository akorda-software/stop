defmodule Stop.Games.Dictionary do
  @moduledoc """
  Diccionarios por categoría en memoria (ETS).

  Ficheros (generados con `mix stop.dict.build`, ver `data/dictionaries/`):

      priv/dictionaries/all/<categoria>.tsv   nombres propios, válidos en cualquier idioma
      priv/dictionaries/<locale>/<categoria>.tsv   nombres comunes (animal, color...)

  Cada línea es `clave` o `clave<TAB>forma bonita`. La clave ya viene normalizada
  con `compact/1`. Las líneas con forma bonita son el núcleo («core»): además de la
  búsqueda exacta participan en la búsqueda aproximada (erratas).

  Orden de búsqueda de una respuesta:

    1. exacta (sin mayúsculas, tildes, espacios ni guiones; la ñ cuenta como letra)
    2. variantes: plural y femenino (`gatos`, `abogada`, `cherries`)
    3. aproximada: misma primera letra, distancia de edición pequeña sobre una
       forma fonética (b/v, ll/y, z/c, h muda...). Solo contra el núcleo.
  """
  use GenServer

  require Logger

  @table :stop_dictionary
  @locales ~w(es en)

  # Categorías de nombres propios: un solo fichero compartido por todos los idiomas.
  @universal ~w(nombre apellido ciudad capital pais marca pelicula libro cancion actor
                cantante deportista rio montana coche)

  # Una respuesta de la categoría de la izquierda también vale si está en estas.
  @includes %{
    "ciudad" => ["capital"],
    "animal" => ["ave", "pez", "insecto"],
    "planta" => ["arbol", "fruta"],
    "comida" => ["fruta"],
    "marca" => ["coche"]
  }

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  end

  def universal_categories, do: @universal
  def locales, do: @locales

  @doc """
  Busca una respuesta. Devuelve `{:ok, match}` o `{:error, motivo}`.

  `match` es `%{kind: :exact | :variant | :fuzzy, key: clave_canónica, display: texto | nil}`.
  Motivos: `:empty`, `:too_short`, `:wrong_letter`, `:not_in_dictionary`.
  """
  def match(locale, category_id, word, letter) when is_binary(word) do
    key = compact(word)
    norm_letter = letter |> compact() |> String.first()

    cond do
      key == "" ->
        {:error, :empty}

      String.length(key) < 2 ->
        {:error, :too_short}

      norm_letter in [nil, ""] or not String.starts_with?(key, norm_letter) ->
        {:error, :wrong_letter}

      true ->
        lookup(normalize_locale(locale), category_id, key)
    end
  end

  def match(_, _, _, _), do: {:error, :empty}

  def validate(locale, category_id, word, letter) do
    case match(locale, category_id, word, letter) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  def valid?(locale, category_id, word, letter) do
    match(locale, category_id, word, letter) |> elem(0) == :ok
  end

  def starts_with_letter?(word, letter) when is_binary(word) do
    key = compact(word)
    norm_letter = letter |> compact() |> String.first()
    key != "" and norm_letter not in [nil, ""] and String.starts_with?(key, norm_letter)
  end

  def starts_with_letter?(_, _), do: false

  @doc "Clave canónica para agrupar respuestas repetidas."
  def canonical_key(%{key: key}), do: key

  def stats do
    %{
      size: :ets.info(@table, :size),
      memory_bytes: :ets.info(@table, :memory) * :erlang.system_info(:wordsize)
    }
  rescue
    _ -> %{size: 0, memory_bytes: 0}
  end

  def reload, do: GenServer.call(__MODULE__, :reload, :infinity)

  # ---------------------------------------------------------------------------
  # Normalización (compartida con `mix stop.dict.build`)
  # ---------------------------------------------------------------------------

  @doc "Minúsculas, sin tildes ni diéresis (la ñ se conserva), espacios colapsados."
  def normalize(word) do
    word
    |> to_string()
    |> String.trim()
    |> String.downcase()
    |> String.replace("ñ", "\x00")
    |> String.normalize(:nfd)
    |> String.replace(~r/\p{Mn}/u, "")
    |> String.replace("\x00", "ñ")
    |> String.replace(~r/\s+/u, " ")
  end

  @doc "Como `normalize/1` pero solo letras latinas, ñ y dígitos (sin espacios, guiones ni signos)."
  def compact(word) do
    word |> normalize() |> String.replace(~r/[^a-z0-9ñ]/u, "")
  end

  @doc """
  Forma fonética para la búsqueda aproximada: conserva la primera letra y
  simplifica el resto (ll→y, v→b, z/ce/ci→s, h muda, qu/ca/co/cu→k, letras dobles).
  """
  def phonetic(""), do: ""

  def phonetic(key) do
    {first, rest} = String.split_at(key, 1)

    rest =
      rest
      |> String.replace("ll", "y")
      |> String.replace(~r/(?<!c)h/u, "")
      |> String.replace("v", "b")
      |> String.replace("z", "s")
      |> String.replace(~r/c(?=[ei])/u, "s")
      |> String.replace("qu", "k")
      |> String.replace(~r/c(?=[aou]|$)/u, "k")
      |> String.replace(~r/(.)\1+/u, "\\1")

    first <> rest
  end

  # ---------------------------------------------------------------------------
  # Búsqueda
  # ---------------------------------------------------------------------------

  defp lookup(locale, category_id, key) do
    sources = sources(locale, category_id)

    with :miss <- exact(sources, key, :exact),
         :miss <- variants(sources, key),
         :miss <- fuzzy(sources, key) do
      {:error, :not_in_dictionary}
    end
  end

  defp sources(locale, category_id) do
    [category_id | Map.get(@includes, category_id, [])]
    |> Enum.map(&{scope(locale, &1), &1})
  end

  defp scope(_locale, category_id) when category_id in @universal, do: "all"
  defp scope(locale, _category_id), do: locale

  defp exact(sources, key, kind) do
    Enum.find_value(sources, :miss, fn {scope, cat} ->
      case :ets.lookup(@table, {scope, cat, key}) do
        [{_, display}] -> {:ok, %{kind: kind, key: key, display: display}}
        [] -> nil
      end
    end)
  end

  defp variants(sources, key) do
    key
    |> variant_keys()
    |> Enum.find_value(:miss, fn variant ->
      case exact(sources, variant, :variant) do
        {:ok, _} = hit -> hit
        :miss -> nil
      end
    end)
  end

  @doc false
  def variant_keys(key) do
    candidates =
      [
        # plurales
        strip_suffix(key, "es"),
        strip_suffix(key, "s"),
        replace_suffix(key, "ies", "y"),
        replace_suffix(key, "ces", "z"),
        # femeninos: abogada -> abogado, abogadas -> abogado, doctora -> doctor, actriz -> actor
        replace_suffix(key, "as", "o"),
        replace_suffix(key, "as", "os"),
        replace_suffix(key, "a", "o"),
        strip_suffix(key, "a"),
        strip_suffix(key, "as"),
        replace_suffix(key, "trices", "tor"),
        replace_suffix(key, "triz", "tor"),
        replace_suffix(key, "esa", "e")
      ]

    candidates
    |> Enum.reject(&(is_nil(&1) or String.length(&1) < 2 or &1 == key))
    |> Enum.uniq()
  end

  defp strip_suffix(key, suffix), do: replace_suffix(key, suffix, "")

  defp replace_suffix(key, suffix, replacement) do
    if String.ends_with?(key, suffix) and byte_size(key) > byte_size(suffix) + 1 do
      binary_part(key, 0, byte_size(key) - byte_size(suffix)) <> replacement
    end
  end

  defp fuzzy(sources, key) do
    phon = phonetic(key)
    len = String.length(phon)
    max_dist = max_distance(String.length(key))
    first = String.first(key)

    best =
      for {scope, cat} <- sources,
          l <- (len - max_dist)..(len + max_dist)//1,
          l > 0,
          {cand_phon, display} <- bucket(scope, cat, first, l),
          dist = distance(phon, cand_phon, max_dist),
          dist <= max_dist,
          reduce: nil do
        nil -> {dist, display}
        {best_dist, _} = acc -> if dist < best_dist, do: {dist, display}, else: acc
      end

    case best do
      nil -> :miss
      {_dist, display} -> {:ok, %{kind: :fuzzy, key: compact(display), display: display}}
    end
  end

  # Tolerancia según la longitud de lo escrito: en palabras de <=4 letras solo
  # coincidencia fonética exacta (p. ej. "zoro" -> "Zorro", evita falsos positivos como "mesa" -> "mena").
  defp max_distance(n) when n <= 4, do: 0
  defp max_distance(n) when n <= 8, do: 1
  defp max_distance(_n), do: 2

  defp bucket(scope, cat, first, len) do
    case :ets.lookup(@table, {:fz, scope, cat, first, len}) do
      [{_, entries}] -> entries
      [] -> []
    end
  end

  @doc """
  Distancia de Damerau-Levenshtein (transposición de vecinas incluida) con corte:
  devuelve `max + 1` en cuanto se sabe que la distancia supera `max`.
  """
  def distance(a, b, max \\ 2)
  def distance(a, a, _max), do: 0

  def distance(a, b, max) do
    a = String.graphemes(a)
    b = String.graphemes(b)

    if abs(length(a) - length(b)) > max do
      max + 1
    else
      do_distance(List.to_tuple(a), List.to_tuple(b), max)
    end
  end

  defp do_distance(a, b, max) do
    la = tuple_size(a)
    lb = tuple_size(b)
    row0 = Enum.to_list(0..lb)

    {result, _prev, cur} =
      Enum.reduce_while(1..la, {nil, nil, row0}, fn i, {_, prev_prev, prev} ->
        ai = elem(a, i - 1)
        prev_t = List.to_tuple(prev)
        pp_t = prev_prev && List.to_tuple(prev_prev)

        cur =
          Enum.reduce(1..lb, [i], fn j, [left | _] = acc ->
            bj = elem(b, j - 1)
            cost = if ai == bj, do: 0, else: 1

            v =
              min(
                min(elem(prev_t, j) + 1, left + 1),
                elem(prev_t, j - 1) + cost
              )

            v =
              if pp_t && i > 1 && j > 1 && ai == elem(b, j - 2) && elem(a, i - 2) == bj do
                min(v, elem(pp_t, j - 2) + 1)
              else
                v
              end

            [v | acc]
          end)
          |> Enum.reverse()

        if Enum.min(cur) > max do
          {:halt, {max + 1, prev, cur}}
        else
          {:cont, {nil, prev, cur}}
        end
      end)

    case result do
      nil -> min(List.last(cur), max + 1)
      v -> v
    end
  end

  defp normalize_locale(l) when l in ["en", :en], do: "en"
  defp normalize_locale(_), do: "es"

  # ---------------------------------------------------------------------------
  # Carga
  # ---------------------------------------------------------------------------

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :set, :public, read_concurrency: true])
    load_all()
    {:ok, %{}}
  end

  @impl true
  def handle_call(:reload, _from, state) do
    :ets.delete_all_objects(@table)
    load_all()
    {:reply, :ok, state}
  end

  defp load_all do
    started = System.monotonic_time(:millisecond)
    base = Path.join(:code.priv_dir(:stop) |> to_string(), "dictionaries")

    for scope <- ["all" | @locales],
        path <- Path.wildcard(Path.join([base, scope, "*.tsv"])) do
      load_file(path, scope, Path.basename(path, ".tsv"))
    end

    Logger.info(
      "Diccionarios cargados: #{:ets.info(@table, :size)} entradas en " <>
        "#{System.monotonic_time(:millisecond) - started} ms"
    )
  end

  defp load_file(path, scope, cat) do
    buckets =
      path
      |> File.stream!()
      |> Enum.reduce(%{}, fn line, acc ->
        case line |> String.trim_trailing("\n") |> String.split("\t", parts: 2) do
          [""] ->
            acc

          [key] ->
            :ets.insert(@table, {{scope, cat, key}, nil})
            acc

          [key, display] ->
            :ets.insert(@table, {{scope, cat, key}, display})
            phon = phonetic(key)
            bucket_key = {:fz, scope, cat, String.first(key), String.length(phon)}
            Map.update(acc, bucket_key, [{phon, display}], &[{phon, display} | &1])
        end
      end)

    Enum.each(buckets, fn {k, entries} -> :ets.insert(@table, {k, entries}) end)
  end
end
