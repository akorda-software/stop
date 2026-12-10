defmodule Stop.Games.ScoringTest do
  use ExUnit.Case, async: true

  alias Stop.Games.Scoring

  test "scores unique valid words 10, repeated valid words 5, invalid 0" do
    result =
      Scoring.score_round(%{
        letter: "L",
        locale: "es",
        categories: ["animal", "pais"],
        answers: %{
          "p1" => %{"animal" => "León", "pais" => "Luxemburgo"},
          "p2" => %{"animal" => "leon", "pais" => "Lobo"},
          "p3" => %{"animal" => "Lobo", "pais" => ""}
        }
      })

    assert result.per_player == %{"p1" => 15, "p2" => 5, "p3" => 10}
    assert result.per_cell["p1"]["animal"].points == 5
    assert result.per_cell["p2"]["animal"].points == 5
    assert result.per_cell["p3"]["animal"].points == 10
    assert result.per_cell["p1"]["pais"].points == 10
    assert result.per_cell["p2"]["pais"].points == 0
    assert result.per_cell["p2"]["pais"].reason == :not_in_dictionary
    assert result.per_cell["p3"]["pais"].reason == :empty
  end

  test "groups fuzzy/variant matches under canonical key so duplicates score 5" do
    result =
      Scoring.score_round(%{
        letter: "G",
        locale: "es",
        categories: ["animal"],
        answers: %{
          "p1" => %{"animal" => "Guepardo"},
          "p2" => %{"animal" => "gepardo"},
          "p3" => %{"animal" => "guepardos"}
        }
      })

    assert result.per_cell["p1"]["animal"].points == 5
    assert result.per_cell["p2"]["animal"].points == 5
    assert result.per_cell["p2"]["animal"].reason == :fuzzy
    assert is_binary(result.per_cell["p2"]["animal"].matched)
    assert result.per_cell["p3"]["animal"].points == 5
  end

  test "supports manual accept and reject overrides" do
    result =
      Scoring.score_round(%{
        letter: "L",
        locale: "es",
        categories: ["animal"],
        answers: %{
          "p1" => %{"animal" => "Lagartija inventada"},
          "p2" => %{"animal" => "Lobo"},
          "p3" => %{"animal" => "Gato"}
        },
        overrides: %{
          {"p1", "animal"} => true,
          {"p2", "animal"} => false,
          {"p3", "animal"} => true
        }
      })

    # p1 accepted manually (starts with L)
    assert result.per_cell["p1"]["animal"].valid == true
    assert result.per_cell["p1"]["animal"].points == 10
    assert result.per_cell["p1"]["animal"].reason == :manual_accept

    # p2 rejected manually
    assert result.per_cell["p2"]["animal"].valid == false
    assert result.per_cell["p2"]["animal"].points == 0
    assert result.per_cell["p2"]["animal"].reason == :manual_reject

    # p3 cannot be accepted because wrong letter
    assert result.per_cell["p3"]["animal"].valid == false
    assert result.per_cell["p3"]["animal"].points == 0
  end
end
