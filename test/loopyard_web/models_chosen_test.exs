defmodule LoopyardWeb.ModelsChosenTest do
  use ExUnit.Case, async: true

  import LoopyardWeb.Models

  @google [
    %{value: "gemini-helium", name: "Gemini Helium"},
    %{value: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen"}
  ]

  test "a model the account is not given is not named while another answers" do
    assert chosen(@google, "gemini-4-neon", "gemini-helium") == "gemini-helium"
    assert model_label(@google, "gemini-4-neon", "gemini-helium") =~ "Helium"
  end

  test "one just picked is named before it has answered" do
    assert chosen(@google, "gemini-4-hydrogen", "gemini-helium") == "gemini-4-hydrogen"
  end

  test "one set outside the list stays, when what answers is not listed either" do
    assert chosen(@google, "gemini-4-neon", nil) == "gemini-4-neon"
    assert chosen(@google, "gemini-4-neon", "gemini-4-neon") == "gemini-4-neon"
  end
end
