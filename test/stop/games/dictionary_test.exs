defmodule Stop.Games.DictionaryTest do
  use ExUnit.Case, async: true

  alias Stop.Games.Dictionary

  test "normalize strips accents, lowercases, collapses spaces, and preserves ñ" do
    assert Dictionary.normalize("  España  ") == "españa"
    assert Dictionary.normalize("Árbol") == "arbol"
    assert Dictionary.normalize("Ñandú") == "ñandu"
    assert Dictionary.normalize("Pingüino") == "pinguino"
    assert Dictionary.normalize("  Nueva   York ") == "nueva york"
    assert Dictionary.compact("Spider-Man") == "spiderman"
    assert Dictionary.compact("Génova") == "genova"
  end

  test "validate checks empty, length, starting letter, and category dictionary" do
    assert Dictionary.validate("es", "pais", "", "E") == {:error, :empty}
    assert Dictionary.validate("es", "pais", "   ", "E") == {:error, :empty}
    assert Dictionary.validate("es", "pais", "E", "E") == {:error, :too_short}
    assert Dictionary.validate("es", "pais", "á", "A") == {:error, :too_short}
    assert Dictionary.validate("es", "pais", "Francia", "E") == {:error, :wrong_letter}
    assert Dictionary.validate("es", "pais", "Elefante", "E") == {:error, :not_in_dictionary}
    assert Dictionary.validate("es", "pais", "España", "E") == :ok
    assert Dictionary.validate("es", "animal", "León", "L") == :ok
    assert Dictionary.validate("es", "animal", "leon", "L") == :ok
    assert Dictionary.validate("en", "animal", "Dog", "D") == :ok
  end

  test "accepts reported real-world examples and cross-category includes" do
    assert {:ok, _} = Dictionary.match("es", "nombre", "Gerard", "G")
    assert {:ok, _} = Dictionary.match("es", "ciudad", "genova", "G")
    assert {:ok, _} = Dictionary.match("es", "ciudad", "GÉNOVA", "G")
    assert {:ok, _} = Dictionary.match("es", "comida", "granada", "G")
    assert {:ok, _} = Dictionary.match("es", "profesion", "guerrero", "G")
    # Ciudad incluye capital, animal incluye ave/pez/insecto
    assert {:ok, _} = Dictionary.match("es", "animal", "aguila", "A")
    assert {:ok, _} = Dictionary.match("es", "ciudad", "Madrid", "M")
  end

  test "accepts plurals, feminine forms, and mild typos / phonetic errors" do
    # Plurales y femeninos
    assert {:ok, _} = Dictionary.match("es", "animal", "guepardos", "G")
    assert {:ok, _} = Dictionary.match("es", "profesion", "abogada", "A")
    assert {:ok, _} = Dictionary.match("es", "profesion", "guerrera", "G")

    # Erratas y fonética (b/v, h muda, falta ñ, letras dobles, letra transpuesta)
    assert {:ok, %{kind: :fuzzy}} = Dictionary.match("es", "animal", "gepardo", "G")
    assert {:ok, %{kind: :fuzzy}} = Dictionary.match("es", "animal", "zoro", "Z")
    assert {:ok, %{kind: :fuzzy}} = Dictionary.match("es", "pais", "espana", "E")
    assert {:ok, %{kind: :fuzzy}} = Dictionary.match("es", "ciudad", "genoba", "G")

    # Palabras cortas no aceptan erratas arbitrarias (evita falsos positivos)
    assert {:error, :not_in_dictionary} = Dictionary.match("es", "animal", "ozx", "O")
    assert {:error, :not_in_dictionary} = Dictionary.match("es", "animal", "mesa", "M")
  end

  test "ñ does not match letter N" do
    assert Dictionary.validate("es", "comida", "Ñoquis", "N") == {:error, :wrong_letter}
    refute Dictionary.starts_with_letter?("Ñoquis", "N")
    assert Dictionary.starts_with_letter?("Águila", "A")
  end

  test "damerau-levenshtein distance handles substitutions, insertions, deletions, and transpositions" do
    assert Dictionary.distance("gato", "gato", 2) == 0
    assert Dictionary.distance("gato", "gtao", 2) == 1
    assert Dictionary.distance("guepardo", "gepardo", 2) == 1
    assert Dictionary.distance("abcd", "wxyz", 2) == 3
  end
end
