defmodule LoopyardWeb.KernelLine do
  @moduledoc """
  A machine's kernel in one quiet line (`Loopyard.Kernels`): what it is
  doing in plain words, then the bundle it runs and its own build. Calm:
  grey at rest, the warn tone only when it went back or would not take a
  bundle. A machine with no kernel (a runner started by hand, as today)
  has no line.
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look, only: [tone_class: 1]

  attr :kernel, :map, required: true, doc: "`Loopyard.Kernels.get/1`"
  attr :bundle, :map, default: nil, doc: "`Loopyard.Bundle.current/0`, to name it"

  @doc "The line's parts, inline, for the caller to set where it belongs."
  def line(assigns) do
    {text, tone} = words(assigns.kernel, assigns.bundle, LoopyardWeb.Flow.name())
    assigns = assign(assigns, text: text, tone: tone)

    ~H"""
    <span data-kernel-step class={@tone && tone_class(@tone)}>{@text}</span><span :if={
      @kernel.about["build"]
    }>{" · kernel " <> String.slice(@kernel.about["build"], 0, 8)}</span>
    """
  end

  @doc """
  What the kernel is doing, in words a person reads, and its tone (nil,
  or `:warn`). `server` is what this Loopyard is called.
  """
  def words(%{connected: false}, _bundle, server), do: {"Waiting to hear from #{server}", nil}

  def words(%{step: step, running: running} = kernel, bundle, _server) do
    label = &label(&1, bundle)

    case step do
      {:fetching, _hash, have, of} ->
        {"Getting the software, #{have} of #{of}", nil}

      {:verifying, _hash} ->
        {"Loading", nil}

      {:loading, _hash} ->
        {"Loading", nil}

      {:trial, hash} ->
        {"Starting #{label.(hash)}", nil}

      {:good, hash} ->
        {"Running #{label.(hash)}", nil}

      {:rolled_back, _from, to, why} when is_binary(to) ->
        {"Went back to #{label.(to)}: #{why}", :warn}

      {:rolled_back, from, nil, why} ->
        {"Stopped #{label.(from)}: #{why}", :warn}

      {:refused, hash, _why, reason} ->
        {"Did not take #{label.(hash)}: #{reason}", :warn}

      nil when is_binary(running) and kernel.state == :trial ->
        {"Starting #{label.(running)}", nil}

      nil when is_binary(running) ->
        {"Running #{label.(running)}", nil}

      nil ->
        {"Checked in", nil}
    end
  end

  # A bundle by its name when it is this server's, else by its hash's start.
  defp label(hash, %{hash: hash, name: name}), do: "#{name} (#{short(hash)})"
  defp label(hash, _bundle), do: short(hash)

  defp short(hash), do: binary_part(hash, 0, 8)
end
