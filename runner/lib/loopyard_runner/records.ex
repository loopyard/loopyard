defmodule LoopyardRunner.Records do
  @moduledoc """
  Where each coding agent keeps the record of a session on this machine, so
  that one can be carried to another (`LoopyardRunner.Pack`). Each lays its
  files out in its own way, which only its own module here knows; a new one
  is a module and a line below.

  The mothership names a session by the harness and the ids. They are
  checked here, before any module makes a path of them.
  """

  @doc """
  The folder a session's files are relative to and what is there now, as
  `{name, path}`. `unit` has a checked `"session"`, and a checked
  `"account"` or an absolute `"cwd"` when it has either.
  """
  @callback find(unit :: map()) :: {:ok, Path.t(), [{Path.t(), Path.t()}]} | :error

  @harnesses %{
    "claude" => __MODULE__.Claude,
    "codex" => __MODULE__.Codex,
    "gemini" => __MODULE__.Antigravity
  }

  @doc "The same, or `:error` for a kind or an id this runner does not know."
  def find(%{"kind" => "session", "harness" => harness, "session" => id} = unit)
      when is_map_key(@harnesses, harness) do
    if id?(id) and (unit["account"] == nil or id?(unit["account"])) and
         (unit["cwd"] == nil or absolute?(unit["cwd"])),
       do: @harnesses[harness].find(unit),
       else: :error
  end

  def find(_unit), do: :error

  @doc "Whether this can be part of a file's name and nothing more."
  def id?(id), do: is_binary(id) and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z/, id)

  defp absolute?(cwd), do: is_binary(cwd) and Path.type(cwd) == :absolute
end
