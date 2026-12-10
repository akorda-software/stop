defmodule Stop.Games.Category do
  @moduledoc """
  Pool de categorías del juego Stop.

  Cada categoría tiene id estable, traducciones ES/EN y una pista.
  En partidas random se eligen 10 aleatorias del pool.
  En salas de amigos el creador elige del pool.
  """

  @categories [
    %{
      id: "nombre",
      es: "Nombre",
      en: "First name",
      hint_es: "Nombre propio",
      hint_en: "Given name"
    },
    %{
      id: "apellido",
      es: "Apellido",
      en: "Last name",
      hint_es: "Apellido",
      hint_en: "Family name"
    },
    %{id: "ciudad", es: "Ciudad", en: "City", hint_es: "Ciudad del mundo", hint_en: "World city"},
    %{id: "pais", es: "País", en: "Country", hint_es: "País", hint_en: "Country"},
    %{id: "animal", es: "Animal", en: "Animal", hint_es: "Animal", hint_en: "Animal"},
    %{
      id: "planta",
      es: "Planta / Flor",
      en: "Plant / Flower",
      hint_es: "Planta o flor",
      hint_en: "Plant or flower"
    },
    %{id: "comida", es: "Comida", en: "Food", hint_es: "Comida o plato", hint_en: "Food or dish"},
    %{
      id: "fruta",
      es: "Fruta / Verdura",
      en: "Fruit / Veggie",
      hint_es: "Fruta o verdura",
      hint_en: "Fruit or vegetable"
    },
    %{id: "bebida", es: "Bebida", en: "Drink", hint_es: "Bebida", hint_en: "Drink"},
    %{id: "color", es: "Color", en: "Color", hint_es: "Color", hint_en: "Color"},
    %{
      id: "profesion",
      es: "Profesión",
      en: "Profession",
      hint_es: "Profesión u oficio",
      hint_en: "Job"
    },
    %{id: "deporte", es: "Deporte", en: "Sport", hint_es: "Deporte", hint_en: "Sport"},
    %{
      id: "instrumento",
      es: "Instrumento",
      en: "Instrument",
      hint_es: "Instrumento musical",
      hint_en: "Musical instrument"
    },
    %{id: "marca", es: "Marca", en: "Brand", hint_es: "Marca comercial", hint_en: "Brand"},
    %{
      id: "pelicula",
      es: "Película / Serie",
      en: "Movie / Show",
      hint_es: "Película o serie",
      hint_en: "Movie or show"
    },
    %{id: "libro", es: "Libro", en: "Book", hint_es: "Libro", hint_en: "Book"},
    %{id: "cancion", es: "Canción", en: "Song", hint_es: "Canción", hint_en: "Song"},
    %{
      id: "actor",
      es: "Actor / Actriz",
      en: "Actor",
      hint_es: "Actor o actriz",
      hint_en: "Actor"
    },
    %{
      id: "cantante",
      es: "Cantante / Grupo",
      en: "Singer / Band",
      hint_es: "Cantante o grupo",
      hint_en: "Singer or band"
    },
    %{
      id: "deportista",
      es: "Deportista",
      en: "Athlete",
      hint_es: "Deportista famoso",
      hint_en: "Famous athlete"
    },
    %{
      id: "rio",
      es: "Río / Mar",
      en: "River / Sea",
      hint_es: "Río, mar o lago",
      hint_en: "River, sea or lake"
    },
    %{
      id: "montana",
      es: "Montaña",
      en: "Mountain",
      hint_es: "Montaña o cordillera",
      hint_en: "Mountain"
    },
    %{id: "idioma", es: "Idioma", en: "Language", hint_es: "Idioma", hint_en: "Language"},
    %{
      id: "capital",
      es: "Capital",
      en: "Capital",
      hint_es: "Capital del mundo",
      hint_en: "World capital"
    },
    %{
      id: "ropa",
      es: "Ropa",
      en: "Clothing",
      hint_es: "Prenda de ropa",
      hint_en: "Clothing item"
    },
    %{
      id: "mueble",
      es: "Mueble / Objeto casa",
      en: "Furniture",
      hint_es: "Cosa de casa",
      hint_en: "Household item"
    },
    %{
      id: "coche",
      es: "Coche / Marca coche",
      en: "Car",
      hint_es: "Marca o modelo",
      hint_en: "Car brand/model"
    },
    %{id: "insecto", es: "Insecto", en: "Insect", hint_es: "Insecto", hint_en: "Insect"},
    %{id: "ave", es: "Ave", en: "Bird", hint_es: "Pájaro o ave", hint_en: "Bird"},
    %{id: "pez", es: "Pez", en: "Fish", hint_es: "Pez", hint_en: "Fish"},
    %{id: "arbol", es: "Árbol", en: "Tree", hint_es: "Árbol", hint_en: "Tree"},
    %{id: "herramienta", es: "Herramienta", en: "Tool", hint_es: "Herramienta", hint_en: "Tool"}
  ]

  def all, do: @categories
  def ids, do: Enum.map(@categories, & &1.id)

  def get(id), do: Enum.find(@categories, &(&1.id == id))

  def label(id, locale \\ "es") do
    case get(id) do
      %{es: es, en: _en} when locale in ["es", "es-ES", :es] -> es
      %{es: _es, en: en} -> en
      nil -> id
    end
  end

  def hint(id, locale \\ "es") do
    case get(id) do
      %{hint_es: es, hint_en: _en} when locale in ["es", "es-ES", :es] -> es
      %{hint_es: _es, hint_en: en} -> en
      nil -> ""
    end
  end

  def classic do
    ~w(nombre apellido ciudad pais animal comida color profesion)
  end

  def random(count \\ 10) do
    @categories |> Enum.shuffle() |> Enum.take(count) |> Enum.map(& &1.id)
  end

  def valid_ids?(ids) when is_list(ids) do
    pool = MapSet.new(ids())
    unique = Enum.uniq(ids)

    length(unique) == length(ids) and length(ids) >= 3 and length(ids) <= 12 and
      Enum.all?(ids, &MapSet.member?(pool, &1))
  end

  def valid_ids?(_), do: false
end
