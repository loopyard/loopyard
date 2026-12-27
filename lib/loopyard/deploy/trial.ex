defmodule Loopyard.Deploy.Trial do
  @moduledoc """
  While new code is on trial (`Loopyard.Deploy`): every crash in our code
  is told to the deploy, and a long-lived process whose callback raises is
  held, not ended.

  Held: the callback of a process with a state version
  (`Loopyard.StateVersion`) that raises has changed nothing the process
  holds, since its new state was never returned. So the process waits
  where it is, with that state and that message. Once the old code is back
  it runs the callback again with it, and goes on. Its links, monitors,
  mailbox and pid are what they were, and whoever called it is answered a
  moment later. What the callback had sent or written before it raised is
  done twice.

  Off trial a callback runs as if none of this were here.
  """

  require Logger

  @key {__MODULE__, :deploy}
  @handler :loopyard_deploy
  # Longer than a trial and going back take together.
  @most_ms 120_000

  @doc "The process trying new code now, or nil."
  def deploy, do: :persistent_term.get(@key, nil)

  @doc "New code is on trial from now on; `ours` are the modules a crash counts in."
  def begin(deploy, ours) do
    config = %{deploy: deploy, ours: MapSet.new(ours)}
    :persistent_term.put(@key, deploy)
    :logger.add_handler(@handler, __MODULE__, %{level: :error, config: config})

    :telemetry.attach(@handler, [:tether, :handler, :exception], &__MODULE__.raised/4, config)
    :ok
  end

  @doc false
  # A machine link's handler that raised: Tether answers for it and goes
  # on, so it is no crash. What it was handling is lost; the sender's own
  # numbering has it sent again (`Loopyard.Agents.Server`).
  def raised(_event, _measured, %{kind: kind, reason: reason, stacktrace: stack}, c)
      when is_list(stack) do
    if at = ours(stack, c.ours),
      do: send(c.deploy, {:trial, {:crashed, "#{at}: #{said(kind, reason, stack)}"}})
  end

  def raised(_event, _measured, _meta, _config), do: :ok

  def finish do
    :telemetry.detach(@handler)
    :logger.remove_handler(@handler)
    :persistent_term.erase(@key)
    :ok
  end

  @doc "Run a callback: `module.name(args)`, whose body is `fun`."
  def run(module, name, args, fun) do
    case deploy() do
      nil -> fun.()
      deploy -> tried(module, name, args, fun, deploy)
    end
  end

  defp tried(module, name, args, fun, deploy) do
    result =
      try do
        {:ok, fun.()}
      catch
        # A GenServer takes what a callback throws as its answer.
        :throw, value ->
          {:ok, value}

        :exit, reason when reason in [:normal, :shutdown] ->
          {:exit, reason, __STACKTRACE__}

        :exit, {:shutdown, _} = reason ->
          {:exit, reason, __STACKTRACE__}

        kind, reason ->
          {:raised, kind, reason, __STACKTRACE__}
      end

    case result do
      {:ok, value} -> value
      {:exit, reason, stack} -> :erlang.raise(:exit, reason, stack)
      {:raised, kind, reason, stack} -> held(module, name, args, deploy, {kind, reason, stack})
    end
  end

  defp held(module, name, args, deploy, {kind, reason, stack} = raised) do
    where = "#{inspect(module)}.#{name}/#{length(args)}"
    text = "#{where}: #{said(kind, reason, stack)}"

    Logger.error(
      "#{where} raised on trial, and is held: " <> Exception.format(kind, reason, stack)
    )

    watch = Process.monitor(deploy)
    send(deploy, {:trial, {:held, self(), module, text}})
    wait(module, name, args, watch, raised)
  end

  defp wait(module, name, args, watch, {kind, reason, stack} = raised) do
    receive do
      # Its state in the old code's shape again, converted here: a process
      # held in a callback cannot be suspended.
      {:deploy, from, {:down, version, kept}} ->
        {before, [state]} = Enum.split(args, -1)

        case convert(module, version, state, kept) do
          {:ok, state} ->
            send(from, {:trial, {:down, self(), :ok}})
            wait(module, name, before ++ [state], watch, raised)

          {:error, why} ->
            send(from, {:trial, {:down, self(), {:error, why}}})
            wait(module, name, args, watch, raised)
        end

      {:deploy, _from, :back} ->
        Process.demonitor(watch, [:flush])
        apply(module, name, args)

      {:DOWN, ^watch, _, _, _} ->
        :erlang.raise(kind, reason, stack)
    after
      @most_ms -> :erlang.raise(kind, reason, stack)
    end
  end

  defp convert(module, version, state, kept) do
    case module.code_change({:down, version}, state, kept) do
      {:ok, state} -> {:ok, state}
      _other -> {:error, "its code_change/3 did not answer {:ok, state}"}
    end
  rescue
    error -> {:error, said(:error, error, __STACKTRACE__)}
  end

  @doc """
  An exception in a few words for a page, so only what was written for a
  person: many (a `KeyError`, a `MatchError`) quote the state they were
  raised over. The server's log has them whole.
  """
  def said(:error, reason, stack) do
    case Exception.normalize(:error, reason, stack) do
      %name{} = error when name in [RuntimeError, UndefinedFunctionError] ->
        error |> Exception.message() |> String.slice(0, 200)

      %name{} ->
        inspect(name)
    end
  end

  def said(:exit, _reason, _stack), do: "it exited"
  def said(kind, _reason, _stack), do: "#{kind}"

  @doc false
  # The logger handler: a crash with our code in its stack.
  def log(%{meta: %{crash_reason: {reason, stack}}}, %{config: %{deploy: deploy, ours: ours}})
      when is_list(stack) do
    if at = ours(stack, ours),
      do: send(deploy, {:trial, {:crashed, "#{at}: #{said(:error, reason, stack)}"}})

    :ok
  end

  def log(_event, _config), do: :ok

  # The first function of ours in `stack`, in words, or nil.
  defp ours(stack, ours) do
    Enum.find_value(stack, fn
      {module, name, arity, _} when is_atom(module) ->
        arity = if is_list(arity), do: length(arity), else: arity
        if MapSet.member?(ours, module), do: Exception.format_mfa(module, name, arity)

      _ ->
        nil
    end)
  end
end
