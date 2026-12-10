defmodule Mix.Tasks.Stop.Dict.Build do
  @shortdoc "Genera los diccionarios por categoría (Wiktionary, GeoNames, Census, Wikidata)"

  @moduledoc """
  Genera `priv/dictionaries/{all,es,en}/<categoria>.tsv` a partir de:

    * listas curadas a mano: `data/dictionaries/curated/<locale>/<categoria>.txt`
    * Wiktionary (nombres propios, apellidos, animales, colores, ropa, profesiones...)
    * GeoNames (ciudades) y censo de EE. UU. (apellidos)
    * Wikidata (películas, libros, canciones, actores, cantantes, deportistas, marcas, ríos, montañas, coches...)

  Las descargas se guardan en `data/dictionaries/cache/` (fuera de git), así que
  volver a ejecutar la tarea es rápido. `--refresh` borra la caché.

      mix stop.dict.build                 # todas las categorías
      mix stop.dict.build nombre ciudad   # solo esas
      mix stop.dict.build --refresh

  Formato de salida: una línea por clave normalizada (`Dictionary.compact/1`).
  `clave<TAB>Forma bonita` = núcleo (exacta + erratas); `clave` sola = solo exacta.
  """
  use Mix.Task

  alias Stop.Games.Dictionary

  @out "priv/dictionaries"
  @curated "data/dictionaries/curated"
  @cache "data/dictionaries/cache"
  @ua "stop-dict-builder/1.0 (+https://github.com/akorda-software/stop)"
  @wdqs "https://query.wikidata.org/sparql"

  @universal_langs ~s("es","en")
  @article_prefixes ~w(el la los las lo un una unos unas the a an le les il i gli der die das)

  # ---------------------------------------------------------------------------
  # Plan por categoría
  # ---------------------------------------------------------------------------

  defp plan("nombre", "all") do
    [
      {:wikt, "es", ["Categoría:ES:Antropónimos"], 0, true},
      {:wikt, "en",
       [
         "Category:Spanish given names",
         "Category:Catalan given names",
         "Category:Basque given names",
         "Category:Galician given names"
       ], 0, true},
      {:wikt, "en",
       [
         "Category:English given names",
         "Category:French given names",
         "Category:Italian given names",
         "Category:Portuguese given names",
         "Category:German given names"
       ], 0, false}
    ]
  end

  defp plan("apellido", "all") do
    [
      {:wikt, "en", ["Category:Spanish surnames", "Category:Catalan surnames"], 0, true},
      {:wikt, "es", ["Categoría:ES:Apellidos"], 0, false},
      {:wikt, "en",
       [
         "Category:Italian surnames",
         "Category:French surnames",
         "Category:Portuguese surnames",
         "Category:German surnames"
       ], 0, false},
      {:census_surnames, core_top: 4_000, ext_top: 60_000}
    ]
  end

  defp plan("ciudad", "all"), do: [{:geonames}]

  defp plan("capital", "all") do
    [
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         { ?country wdt:P36 ?x . ?country wdt:P31 ?ct .
           VALUES ?ct { wd:Q6256 wd:Q3624078 wd:Q10864048 wd:Q107390 wd:Q3336843 } }
         UNION { ?x wdt:P31 wd:Q5119 }
         { ?x rdfs:label ?l } UNION { ?x skos:altLabel ?l }
         FILTER(LANG(?l) IN (#{@universal_langs}))
       }
       """, []}
    ]
  end

  defp plan("pais", "all") do
    [
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q6256 wd:Q3624078 wd:Q3336843 wd:Q15634554 wd:Q1763527 wd:Q46395 }
         ?x wdt:P31 ?t .
         { ?x rdfs:label ?l } UNION { ?x skos:altLabel ?l }
         FILTER(LANG(?l) IN (#{@universal_langs}))
       }
       """, []},
      {:wd,
       """
       SELECT ?l ?s WHERE {
         VALUES ?t { wd:Q3024240 wd:Q1250464 }
         ?x wdt:P31 ?t ; wikibase:sitelinks ?s . FILTER(?s >= 25)
         ?x rdfs:label ?l . FILTER(LANG(?l) IN (#{@universal_langs}))
       }
       """, core_min: 40}
    ]
  end

  defp plan("marca", "all") do
    [
      wd_class("P31", "Q431289", 12, core_min: 25),
      wd_class("P31", "Q167270", 12, core_min: 25),
      wd_class("P31", "Q4830453", 30, core_min: 50),
      wd_class("P31", "Q891723", 25, core_min: 45),
      wd_class("P31", "Q786820", 10, core_min: 20)
    ]
  end

  defp plan("pelicula", "all") do
    [
      wd_class("P31", "Q11424", 20, core_min: 35, articles: true),
      wd_class("P31", "Q202866", 12, core_min: 25, articles: true),
      wd_class("P31", "Q5398426", 15, core_min: 25, articles: true),
      wd_class("P31", "Q581714", 12, core_min: 20, articles: true)
    ]
  end

  defp plan("libro", "all") do
    [
      wd_class("P31", "Q7725634", 20, core_min: 35, articles: true),
      wd_class("P31", "Q8261", 12, core_min: 25, articles: true),
      wd_class("P31", "Q571", 12, core_min: 25, articles: true),
      wd_class("P31", "Q277759", 12, core_min: 20, articles: true),
      wd_class("P31", "Q25379", 15, core_min: 25, articles: true)
    ]
  end

  defp plan("cancion", "all") do
    [
      wd_class("P31", "Q7366", 12, core_min: 20, articles: true),
      wd_class("P31", "Q134556", 15, core_min: 25, articles: true),
      wd_class("P31", "Q105543609", 10, core_min: 20, articles: true)
    ]
  end

  defp plan("actor", "all") do
    [
      wd_class("P106", "Q33999", 30, core_min: 50, person: true),
      wd_class("P106", "Q10800557", 25, core_min: 45, person: true),
      wd_class("P106", "Q10798782", 25, core_min: 45, person: true)
    ]
  end

  defp plan("cantante", "all") do
    [
      wd_class("P106", "Q177220", 30, core_min: 50, person: true),
      wd_class("P106", "Q488205", 25, core_min: 45, person: true),
      wd_class("P106", "Q2252262", 20, core_min: 35, person: true),
      wd_class("P31", "Q215380", 15, core_min: 28, articles: true),
      wd_class("P31", "Q5741069", 12, core_min: 22, articles: true)
    ]
  end

  defp plan("deportista", "all") do
    [
      wd_class("P106", "Q937857", 35, core_min: 55, person: true),
      wd_class("P106", "Q3665646", 25, core_min: 45, person: true),
      wd_class("P106", "Q10833314", 20, core_min: 35, person: true),
      wd_class("P106", "Q378622", 20, core_min: 35, person: true),
      wd_class("P106", "Q2309784", 20, core_min: 35, person: true),
      wd_class("P106", "Q11513337", 25, core_min: 40, person: true),
      wd_class("P106", "Q11338576", 20, core_min: 35, person: true)
    ]
  end

  defp plan("rio", "all") do
    prefixes =
      ~w(río rio mar lago laguna océano oceano golfo bahía embalse river lake sea ocean gulf bay)

    [
      wd_class("P31", "Q4022", 12, core_min: 20, prefixes: prefixes),
      wd_class("P31", "Q165", 6, core_min: 10, prefixes: prefixes),
      wd_class("P31", "Q23397", 12, core_min: 20, prefixes: prefixes),
      wd_class("P31", "Q9430", 5, core_min: 5, prefixes: prefixes),
      wd_class("P31", "Q39594", 8, core_min: 15, prefixes: prefixes)
    ]
  end

  defp plan("montana", "all") do
    prefixes =
      ~w(monte montes pico picos cordillera sierra macizo volcán volcan cerro montaña montañas mount mont mountains range mt)

    [
      wd_class("P31", "Q8502", 12, core_min: 20, prefixes: prefixes),
      wd_class("P31", "Q46831", 8, core_min: 15, prefixes: prefixes),
      wd_class("P31", "Q8072", 8, core_min: 15, prefixes: prefixes)
    ]
  end

  defp plan("coche", "all") do
    [
      wd_class("P31", "Q786820", 6, core_min: 12),
      wd_class("P31", "Q3231690", 6, core_min: 12, person: true)
    ]
  end

  # --- nombres comunes por idioma -------------------------------------------

  defp plan("animal", "es"), do: [{:wikt, "es", ["Categoría:ES:Animales"], 2, true}]
  defp plan("animal", "en"), do: [{:wikt, "en", ["Category:en:Animals"], 2, true}]

  defp plan("ave", "es"), do: [{:wikt, "es", ["Categoría:ES:Aves"], 1, true}]
  defp plan("ave", "en"), do: [{:wikt, "en", ["Category:en:Birds"], 2, true}]

  defp plan("pez", "es"), do: [{:wikt, "es", ["Categoría:ES:Peces"], 1, true}]
  defp plan("pez", "en"), do: [{:wikt, "en", ["Category:en:Fish"], 2, true}]

  defp plan("insecto", "es"), do: [{:wikt, "es", ["Categoría:ES:Insectos"], 1, true}]
  defp plan("insecto", "en"), do: [{:wikt, "en", ["Category:en:Insects"], 2, true}]

  defp plan("arbol", "es"), do: [{:wikt, "es", ["Categoría:ES:Árboles"], 1, true}]
  defp plan("arbol", "en"), do: [{:wikt, "en", ["Category:en:Trees"], 2, true}]

  defp plan("planta", "es"),
    do: [{:wikt, "es", ["Categoría:ES:Plantas", "Categoría:ES:Flores"], 2, true}]

  defp plan("planta", "en"),
    do: [{:wikt, "en", ["Category:en:Plants", "Category:en:Flowers"], 2, true}]

  defp plan("fruta", "es"),
    do: [{:wikt, "es", ["Categoría:ES:Frutas", "Categoría:ES:Verduras"], 1, true}]

  defp plan("fruta", "en"),
    do: [
      {:wikt, "en", ["Category:en:Fruits", "Category:en:Vegetables", "Category:en:Nuts"], 1, true}
    ]

  defp plan("comida", "es") do
    [
      {:wikt, "es",
       ["Categoría:ES:Alimentos", "Categoría:ES:Gastronomía", "Categoría:ES:Postres"], 1, true},
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q746549 wd:Q2095 wd:Q182940 }
         ?x wdt:P31 ?t ; wikibase:sitelinks ?s . FILTER(?s >= 5)
         ?x rdfs:label ?l . FILTER(LANG(?l) = "es")
       }
       """, []}
    ]
  end

  defp plan("comida", "en") do
    [
      {:wikt, "en", ["Category:en:Foods"], 2, true},
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q746549 wd:Q2095 wd:Q182940 }
         ?x wdt:P31 ?t ; wikibase:sitelinks ?s . FILTER(?s >= 5)
         ?x rdfs:label ?l . FILTER(LANG(?l) = "en")
       }
       """, []}
    ]
  end

  defp plan("bebida", "es") do
    [
      {:wikt, "es", ["Categoría:ES:Bebidas"], 2, true},
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q40050 wd:Q134768 wd:Q154 }
         ?x wdt:P31 ?t ; wikibase:sitelinks ?s . FILTER(?s >= 5)
         ?x rdfs:label ?l . FILTER(LANG(?l) = "es")
       }
       """, []}
    ]
  end

  defp plan("bebida", "en") do
    [
      {:wikt, "en", ["Category:en:Beverages"], 2, true},
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q40050 wd:Q134768 wd:Q154 }
         ?x wdt:P31 ?t ; wikibase:sitelinks ?s . FILTER(?s >= 5)
         ?x rdfs:label ?l . FILTER(LANG(?l) = "en")
       }
       """, []}
    ]
  end

  defp plan("color", "es"), do: [{:wikt, "es", ["Categoría:ES:Colores"], 1, true}]
  defp plan("color", "en"), do: [{:wikt, "en", ["Category:en:Colors"], 2, true}]

  defp plan("profesion", lang) do
    wikt =
      if lang == "es",
        do: {:wikt, "es", ["Categoría:ES:Ocupaciones", "Categoría:ES:Profesiones"], 1, true},
        else: {:wikt, "en", ["Category:en:Occupations"], 2, true}

    [
      wikt,
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q28640 wd:Q12737077 }
         ?x wdt:P31 ?t .
         { ?x rdfs:label ?l } UNION { ?x skos:altLabel ?l } UNION { ?x wdt:P2521 ?l }
         FILTER(LANG(?l) = "#{lang}")
       }
       """, []}
    ]
  end

  defp plan("deporte", lang) do
    wikt =
      if lang == "es",
        do: {:wikt, "es", ["Categoría:ES:Deporte"], 1, true},
        else: {:wikt, "en", ["Category:en:Sports"], 1, true}

    [
      wikt,
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q349 wd:Q31629 wd:Q212434 wd:Q216048 }
         ?x wdt:P31 ?t .
         { ?x rdfs:label ?l } UNION { ?x skos:altLabel ?l }
         FILTER(LANG(?l) = "#{lang}")
       }
       """, []}
    ]
  end

  defp plan("instrumento", lang) do
    wikt =
      if lang == "es",
        do: {:wikt, "es", ["Categoría:ES:Instrumentos musicales"], 1, true},
        else: {:wikt, "en", ["Category:en:Musical instruments"], 1, true}

    [
      wikt,
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         ?x wdt:P31 wd:Q110295396 .
         { ?x rdfs:label ?l } UNION { ?x skos:altLabel ?l }
         FILTER(LANG(?l) = "#{lang}")
       }
       """, []}
    ]
  end

  defp plan("idioma", lang) do
    prefixes = if lang == "es", do: ~w(idioma lengua), else: []

    [
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q34770 wd:Q1288568 wd:Q33742 }
         ?x wdt:P31 ?t ; wikibase:sitelinks ?s . FILTER(?s >= 8)
         { ?x rdfs:label ?l } UNION { ?x skos:altLabel ?l }
         FILTER(LANG(?l) = "#{lang}")
       }
       """, prefixes: prefixes, suffixes: ~w(language languages)}
    ]
  end

  defp plan("ropa", "es"),
    do: [{:wikt, "es", ["Categoría:ES:Vestimenta"], 2, true}]

  defp plan("ropa", "en"),
    do: [{:wikt, "en", ["Category:en:Clothing", "Category:en:Footwear"], 2, true}]

  defp plan("mueble", "es") do
    [
      {:wikt, "es", ["Categoría:ES:Mobiliario"], 2, true},
      {:wd,
       """
       SELECT DISTINCT ?l WHERE {
         VALUES ?t { wd:Q14745 wd:Q212920 }
         ?x wdt:P279* ?t ; wikibase:sitelinks ?s . FILTER(?s >= 4)
         ?x rdfs:label ?l . FILTER(LANG(?l) = "es")
       }
       """, []}
    ]
  end

  defp plan("mueble", "en") do
    [
      {:wikt, "en",
       [
         "Category:en:Furniture",
         "Category:en:Household appliances",
         "Category:en:Kitchenware",
         "Category:en:Containers",
         "Category:en:Cookware and bakeware"
       ], 1, true}
    ]
  end

  defp plan("herramienta", "es"), do: [{:wikt, "es", ["Categoría:ES:Herramientas"], 2, true}]
  defp plan("herramienta", "en"), do: [{:wikt, "en", ["Category:en:Tools"], 2, true}]

  defp plan(_cat, _scope), do: []

  defp wd_class(prop, qid, min_sitelinks, opts) do
    query = """
    SELECT ?l ?s WHERE {
      ?x wdt:#{prop} wd:#{qid} ; wikibase:sitelinks ?s . FILTER(?s >= #{min_sitelinks})
      ?x rdfs:label ?l . FILTER(LANG(?l) IN (#{@universal_langs}))
    }
    """

    {:wd, query, opts}
  end

  # ---------------------------------------------------------------------------
  # Ejecución
  # ---------------------------------------------------------------------------

  @impl Mix.Task
  def run(args) do
    {opts, only, _} = OptionParser.parse(args, strict: [refresh: :boolean])
    Mix.Task.run("compile")
    {:ok, _} = Application.ensure_all_started(:req)

    if opts[:refresh], do: File.rm_rf!(@cache)
    File.mkdir_p!(@cache)

    categories = if only == [], do: Stop.Games.Category.ids(), else: only

    for cat <- categories, scope <- scopes(cat) do
      entries = curated(cat, scope) ++ Enum.flat_map(plan(cat, scope), &fetch/1)
      write(scope, cat, entries)
    end

    :ok
  end

  defp scopes(cat) do
    if cat in Dictionary.universal_categories(), do: ["all"], else: Dictionary.locales()
  end

  defp curated(cat, "all") do
    Enum.flat_map(Dictionary.locales(), &read_curated(cat, &1))
  end

  defp curated(cat, locale), do: read_curated(cat, locale)

  defp read_curated(cat, locale) do
    path = Path.join([@curated, locale, "#{cat}.txt"])

    if File.exists?(path) do
      path |> File.read!() |> String.split("\n", trim: true) |> Enum.map(&{&1, true})
    else
      []
    end
  end

  # Entradas: {texto, core?}
  defp write(scope, cat, entries) do
    table =
      Enum.reduce(entries, %{}, fn {text, core?}, acc ->
        case clean(text) do
          nil ->
            acc

          display ->
            key = Dictionary.compact(display)

            Map.update(acc, key, {display, core?}, fn
              {_d, false} when core? -> {display, true}
              existing -> existing
            end)
        end
      end)
      |> Enum.reject(fn {key, _} -> String.length(key) < 2 or String.length(key) > 40 end)
      |> Enum.sort()

    dir = Path.join(@out, scope)
    File.mkdir_p!(dir)

    body =
      Enum.map(table, fn
        {key, {display, true}} -> [key, ?\t, display, ?\n]
        {key, {_display, false}} -> [key, ?\n]
      end)

    File.write!(Path.join(dir, "#{cat}.tsv"), body)
    core = Enum.count(table, fn {_, {_, c}} -> c end)
    Mix.shell().info("#{scope}/#{cat}: #{length(table)} claves (#{core} núcleo)")
  end

  # Quita paréntesis, comillas y descarta escrituras no latinas.
  defp clean(text) do
    text =
      text
      |> to_string()
      |> String.replace(~r/\s*\([^)]*\)/u, "")
      |> String.replace(~r/[«»"“”]/u, "")
      |> String.trim()

    norm = Dictionary.normalize(text)

    cond do
      text == "" -> nil
      String.length(text) > 40 -> nil
      String.starts_with?(text, "-") -> nil
      not Regex.match?(~r/^[a-z0-9ñ\s'’.\-&,!¡?¿:·]+$/u, norm) -> nil
      not Regex.match?(~r/[a-zñ]/u, norm) -> nil
      true -> text
    end
  end

  # ---------------------------------------------------------------------------
  # Fuentes
  # ---------------------------------------------------------------------------

  defp fetch({:wd, query, opts}) do
    core_min = Keyword.get(opts, :core_min, 0)

    query
    |> sparql()
    |> Enum.flat_map(fn row ->
      label = get_in(row, ["l", "value"])
      sitelinks = row |> get_in(["s", "value"]) |> to_int()
      core? = is_nil(sitelinks) or sitelinks >= core_min
      expand(label, opts) |> Enum.map(&{&1, core?})
    end)
  end

  defp fetch({:wikt, lang, categories, depth, core?}) do
    categories
    |> Enum.flat_map(&wiktionary_members(lang, &1, depth, MapSet.new()))
    |> Enum.uniq()
    |> Enum.map(&{&1, core?})
  end

  defp fetch({:geonames}) do
    big = geonames_rows("cities15000")
    hispanic = ~w(ES MX AR CO CL PE VE EC GT CU BO DO HN PY SV NI CR PA UY PR GQ AD)

    small =
      geonames_rows("cities1000")
      |> Enum.filter(fn row -> Enum.at(row, 8) in hispanic end)

    core =
      Enum.flat_map(big, fn row -> [{Enum.at(row, 1), true}, {Enum.at(row, 2), true}] end)

    alternates =
      Enum.flat_map(big, fn row ->
        row |> Enum.at(3, "") |> String.split(",", trim: true) |> Enum.map(&{&1, false})
      end)

    towns =
      Enum.flat_map(small, fn row -> [{Enum.at(row, 1), false}, {Enum.at(row, 2), false}] end)

    core ++ alternates ++ towns
  end

  defp fetch({:census_surnames, opts}) do
    core_top = Keyword.fetch!(opts, :core_top)
    ext_top = Keyword.fetch!(opts, :ext_top)

    body =
      cached_download(
        "census_surnames_2010.zip",
        "https://www2.census.gov/topics/genealogy/2010surnames/names.zip"
      )

    {:ok, files} = :zip.unzip(body, [:memory])

    {_, csv} =
      Enum.find(files, fn {name, _} -> name |> to_string() |> String.ends_with?(".csv") end)

    csv
    |> String.split("\n", trim: true)
    |> Enum.drop(1)
    |> Enum.take(ext_top)
    |> Enum.with_index()
    |> Enum.flat_map(fn {line, idx} ->
      case String.split(line, ",") do
        [name | _] when name not in ["", "ALL OTHER NAMES"] ->
          [{String.capitalize(name), idx < core_top}]

        _ ->
          []
      end
    end)
  end

  # Variantes de una etiqueta: sin artículo, sin prefijo geográfico, apellido...
  defp expand(nil, _opts), do: []

  defp expand(label, opts) do
    label = String.replace(label, ~r/\s*\([^)]*\)/u, "") |> String.trim()
    words = String.split(label, ~r/\s+/u, trim: true)
    lower = Enum.map(words, &String.downcase/1)

    articles =
      if opts[:articles] && length(words) > 1 && hd(lower) in @article_prefixes,
        do: [Enum.join(tl(words), " ")],
        else: []

    prefixes = Keyword.get(opts, :prefixes, [])

    prefixed =
      if length(words) > 1 and hd(lower) in prefixes do
        rest = tl(words)

        rest =
          if length(rest) > 1 and String.downcase(hd(rest)) in ~w(de del la el of the),
            do: tl(rest),
            else: rest

        [Enum.join(rest, " ")]
      else
        []
      end

    suffixes = Keyword.get(opts, :suffixes, [])

    suffixed =
      if length(words) > 1 and List.last(lower) in suffixes,
        do: [words |> Enum.drop(-1) |> Enum.join(" ")],
        else: []

    person =
      if opts[:person] && length(words) > 1 do
        [Enum.join(tl(words), " "), List.last(words)]
        |> Enum.filter(&(String.length(&1) >= 3))
      else
        []
      end

    Enum.uniq([label | articles ++ prefixed ++ suffixed ++ person])
  end

  defp to_int(nil), do: nil
  defp to_int(v) when is_integer(v), do: v

  defp to_int(v) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> nil
    end
  end

  # --- Wikidata --------------------------------------------------------------

  defp sparql(query) do
    cache_file = Path.join(@cache, "wd-" <> hash(query) <> ".json")

    if File.exists?(cache_file) do
      cache_file |> File.read!() |> Jason.decode!()
    else
      case sparql_request(query, 1) do
        {:ok, rows} ->
          File.write!(cache_file, Jason.encode!(rows))
          Process.sleep(800)
          rows

        :error ->
          []
      end
    end
  end

  defp sparql_request(query, attempt) do
    resp =
      Req.post(@wdqs,
        form: [query: query],
        headers: [{"accept", "application/sparql-results+json"}, {"user-agent", @ua}],
        receive_timeout: 55_000,
        retry: false
      )

    case resp do
      {:ok, %{status: 200, body: %{"results" => %{"bindings" => rows}}}} ->
        {:ok, rows}

      {:ok, %{status: 200, body: body}} when is_binary(body) ->
        {:ok, Jason.decode!(body) |> get_in(["results", "bindings"])}

      other when attempt < 3 ->
        reason =
          case other do
            {:ok, %{status: s}} -> "HTTP #{s}"
            {:error, e} -> inspect(e)
          end

        Mix.shell().info("  Wikidata reintento #{attempt} (#{reason})")
        Process.sleep(attempt * 5_000)
        sparql_request(query, attempt + 1)

      other ->
        Mix.shell().error(
          "  Wikidata omitido tras 3 intentos: #{inspect(other) |> String.slice(0, 160)}"
        )

        :error
    end
  end

  # --- Wiktionary ------------------------------------------------------------

  @excluded_subcats ~r/(body|sound|people|person|collective|anatomy|disease|behaviou?r|derived|names|meat|product|husbandry|equipment|place|term|idiom|cuisine|ingredient|male|female|young|plural|pejorativ|slang|insult|historia|enfermedad|cuerpo|sonido|voces|gentilicio)/iu

  defp wiktionary_members(_lang, _category, depth, _seen) when depth < 0, do: []

  defp wiktionary_members(lang, category, depth, seen) do
    if MapSet.member?(seen, category) do
      []
    else
      seen = MapSet.put(seen, category)
      members = wiktionary_list(lang, category)

      pages = for %{"ns" => 0, "title" => t} <- members, do: t

      subpages =
        for %{"ns" => 14, "title" => t} <- members,
            depth > 0,
            not Regex.match?(@excluded_subcats, t),
            page <- wiktionary_members(lang, t, depth - 1, seen),
            do: page

      pages ++ subpages
    end
  end

  defp wiktionary_list(lang, category) do
    cache_file = Path.join(@cache, "wikt-" <> hash(lang <> category) <> ".json")

    if File.exists?(cache_file) do
      cache_file |> File.read!() |> Jason.decode!()
    else
      members = wiktionary_page(lang, category, nil, [])
      File.write!(cache_file, Jason.encode!(members))
      members
    end
  end

  defp wiktionary_page(lang, category, continue, acc) do
    params =
      [
        action: "query",
        format: "json",
        list: "categorymembers",
        cmtitle: category,
        cmlimit: 500,
        cmtype: "page|subcat",
        cmnamespace: "0|14"
      ] ++ if(continue, do: [cmcontinue: continue], else: [])

    %{status: 200, body: body} =
      Req.get!("https://#{lang}.wiktionary.org/w/api.php",
        params: params,
        headers: [{"user-agent", @ua}],
        receive_timeout: 60_000
      )

    members = get_in(body, ["query", "categorymembers"]) || []
    acc = acc ++ members

    case get_in(body, ["continue", "cmcontinue"]) do
      nil -> acc
      next -> wiktionary_page(lang, category, next, acc)
    end
  end

  # --- GeoNames --------------------------------------------------------------

  defp geonames_rows(name) do
    body =
      cached_download("#{name}.zip", "https://download.geonames.org/export/dump/#{name}.zip")

    {:ok, [{_, tsv}]} = :zip.unzip(body, [:memory])

    tsv
    |> String.split("\n", trim: true)
    |> Enum.map(&String.split(&1, "\t"))
  end

  defp cached_download(file, url) do
    path = Path.join(@cache, file)

    unless File.exists?(path) do
      Mix.shell().info("  descargando #{url}")

      %{status: 200, body: body} =
        Req.get!(url,
          headers: [{"user-agent", @ua}],
          decode_body: false,
          receive_timeout: 300_000
        )

      File.write!(path, body)
    end

    File.read!(path)
  end

  defp hash(text),
    do: :crypto.hash(:sha256, text) |> Base.encode16(case: :lower) |> binary_part(0, 20)
end
