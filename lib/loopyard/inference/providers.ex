defmodule Loopyard.Inference.Providers do
  @moduledoc """
  Registration for launchers and their optional session integrations.
  The original Claude accounts have a nil kind on disk.
  """

  @harnesses [Loopyard.Claude.Harness, Loopyard.Codex.Harness, Loopyard.Gemini.Harness] ++
               Application.compile_env(:loopyard, :provider_modules, [])
  @providers Loopyard.Inference.Harness.registry!(Enum.map(@harnesses, & &1.registration()))

  def inline_sign_in(account) do
    case for_account(account).sign_in do
      %{renew: module} when is_atom(module) -> module
      _ -> nil
    end
  end

  def interactive, do: Enum.filter(@providers, & &1.sign_in)

  # Older records have only the human label. Never apply Claude policy
  # to a new, unknown provider while reading its history.
  def recorded(%{"provider" => kind}), do: recorded_kind(kind)

  def recorded(%{"harness" => name}) when is_binary(name),
    do: Enum.find_value(@providers, :unknown, fn p -> if p.name == name, do: p.kind end)

  def recorded(_), do: "claude"

  defp recorded_kind(kind), do: if(kind in kinds(), do: kind, else: :unknown)

  def for_account(account), do: fetch(kind(account))
  def all, do: @providers
  def kinds, do: Enum.map(@providers, & &1.kind)
  def choices, do: Enum.map(interactive(), &{&1.account, &1.name, &1.maker})
  def kind(%{kind: kind}) when is_binary(kind), do: kind
  def kind(_), do: "claude"

  def fetch(:unknown),
    do: %{approvals: Loopyard.Inference.Approvals.Manual, tasks: Loopyard.Inference.Tasks.None}

  for provider <- @providers do
    def fetch(unquote(provider.kind)), do: unquote(Macro.escape(provider))
  end
end
