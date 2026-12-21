defmodule LoopyardRunner.OS.Probe do
  @moduledoc """
  Run a short, read-only host command with a single deadline. Drop partial
  listings. Leave the worker alive just long enough to stop its own process
  if the OS takes too long to spawn it or collect its output.
  """

  def run(exe, args, timeout, env \\ []) do
    deadline = System.monotonic_time(:millisecond) + timeout
    task = Task.async(fn -> run_until(exe, args, deadline, env) end)

    case Task.yield(task, timeout) do
      {:ok, result} ->
        result

      nil ->
        # Killing just the Elixir task can leave the command running.
        Task.ignore(task)
        :timeout

      _ ->
        :error
    end
  end

  defp run_until(exe, args, deadline, env) do
    case System.find_executable(exe) do
      nil ->
        :error

      path ->
        env = for {k, v} <- env, do: {String.to_charlist(k), String.to_charlist(v)}

        port =
          Port.open({:spawn_executable, path}, [
            :binary,
            :exit_status,
            :stderr_to_stdout,
            args: args,
            env: env
          ])

        collect(port, deadline, [])
    end
  rescue
    _ -> :error
  end

  defp collect(port, deadline, chunks) do
    remaining = deadline - System.monotonic_time(:millisecond)

    if remaining > 0 do
      receive do
        {^port, {:data, bytes}} ->
          collect(port, deadline, [bytes | chunks])

        {^port, {:exit_status, status}} ->
          {:ok, {chunks |> Enum.reverse() |> IO.iodata_to_binary(), status}}
      after
        remaining -> stop(port)
      end
    else
      stop(port)
    end
  end

  defp stop(port) do
    with {:os_pid, pid} <- Port.info(port, :os_pid) do
      LoopyardRunner.OS.signal("KILL", [pid])
    end

    :timeout
  end
end
