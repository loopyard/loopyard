defmodule Loopyard.SignInLog do
  @moduledoc """
  What happened to every device's way in, kept on disk so a device that
  could not get in can be traced afterwards: a code asked for, a device
  allowed or removed, a pass given, shown, taken or refused, and why.

  One line each, in `<home>/logs/sign-in.log`, readable by this account
  only. It names devices, copies of the app (`install`, not a secret) and
  addresses. It never holds a pass, a session or a code: what lets anyone
  in stays out of it. At a megabyte it starts again, keeping the last one
  as `sign-in.log.1`.

  Some events come from anyone who can reach the server, signed in or
  not (a pass refused, a code asked for). So what goes in is cut short
  (each value at most #{100} characters, an `install` that is not one
  written as `invalid`), and those events are written at most #{120} a
  minute, with one line saying how many were left out: nobody can push
  what happened before them out of the log by sending requests.
  """
  require Logger

  @most 1_000_000
  @longest 100

  # Said by whoever reaches the server; the rest only by someone signed in.
  @strangers ~w(pass-refused pass-missing pass-not-from-app pass-withheld code-asked code-busy)
  @per_minute 120

  @doc "The log's file."
  def path, do: Path.join([Loopyard.home(), "logs", "sign-in.log"])

  @doc """
  Note `event` with its `facts` (a keyword list). Also said to the
  server's own log, so it is seen as it happens.
  """
  def note(event, facts \\ []) do
    if event in @strangers do
      case room() do
        :ok -> say(event, facts)
        {:left_out, n} -> if n == 1, do: say("left-out", reason: "too-many-a-minute")
      end
    else
      say(event, facts)
    end

    :ok
  end

  defp say(event, facts) do
    line =
      Enum.join(
        [DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(), event] ++
          for({key, value} <- facts, value not in [nil, ""], do: "#{key}=#{format(key, value)}"),
        " "
      )

    Logger.info("sign-in: " <> line)
    write(line)
  end

  # Strangers' events in this minute: counted in one place shared by every
  # process, so the limit holds however many requests arrive at once.
  defp room do
    minute = div(System.system_time(:second), 60)

    counter =
      case :persistent_term.get({__MODULE__, :counter}, nil) do
        nil ->
          counter = :atomics.new(2, [])
          :persistent_term.put({__MODULE__, :counter}, counter)
          counter

        counter ->
          counter
      end

    if :atomics.exchange(counter, 1, minute) != minute, do: :atomics.put(counter, 2, 0)
    n = :atomics.add_get(counter, 2, 1)
    if n <= @per_minute, do: :ok, else: {:left_out, n - @per_minute}
  end

  @doc false
  # For tests: a new minute, as far as counting goes.
  def new_minute do
    with counter when counter != nil <- :persistent_term.get({__MODULE__, :counter}, nil),
         do: :atomics.put(counter, 1, 0)

    :ok
  end

  defp format(:install, value) do
    if Loopyard.People.install?(value), do: value, else: "invalid"
  end

  defp format(_key, value), do: format(value)

  defp format(value) when is_binary(value) do
    value = value |> String.replace(~r/[[:cntrl:]]/u, "?") |> String.slice(0, @longest)
    if value =~ ~r/[\s"=]/, do: inspect(value), else: value
  end

  defp format(value) when is_atom(value) or is_number(value), do: format(to_string(value))
  defp format(value), do: format(inspect(value))

  # One writer: lines go through this process's mailbox in the order they
  # were noted, so two never race the move to `.1`, and nobody waits on a
  # lock. Outside the running server (a command line) the caller writes.
  defp write(line) do
    case Process.whereis(__MODULE__) do
      nil -> append(line)
      writer -> GenServer.call(writer, {:write, line})
    end

    :ok
  catch
    # A log that cannot be written never keeps anyone out.
    :exit, reason -> Logger.warning("sign-in log: #{inspect(reason)}")
  end

  use GenServer
  use Loopyard.StateVersion, version: 1, keys: []

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil), do: {:ok, nil}

  @impl true
  def handle_call({:write, line}, _from, state), do: {:reply, append(line), state}

  defp append(line) do
    file = path()
    File.mkdir_p!(Path.dirname(file))
    File.chmod(Path.dirname(file), 0o700)

    with {:ok, %{size: size}} when size > @most <- File.stat(file),
         do: File.rename(file, file <> ".1")

    # Readable by this account before anything is in it.
    unless File.exists?(file) do
      File.touch!(file)
      File.chmod!(file, 0o600)
    end

    File.write!(file, line <> "\n", [:append])
  rescue
    error -> Logger.warning("sign-in log: #{Exception.message(error)}")
  end

  @doc "The last `n` lines, newest last."
  def tail(n \\ 50) do
    case File.read(path()) do
      {:ok, text} -> text |> String.split("\n", trim: true) |> Enum.take(-n)
      _ -> []
    end
  end
end
