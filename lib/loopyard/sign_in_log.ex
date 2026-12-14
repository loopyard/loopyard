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
  """
  require Logger

  @most 1_000_000

  @doc "The log's file."
  def path, do: Path.join([Loopyard.home(), "logs", "sign-in.log"])

  @doc """
  Note `event` with its `facts` (a keyword list). Also said to the
  server's own log, so it is seen as it happens.
  """
  def note(event, facts \\ []) do
    line =
      Enum.join(
        [DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(), event] ++
          for({key, value} <- facts, value not in [nil, ""], do: "#{key}=#{format(value)}"),
        " "
      )

    Logger.info("sign-in: " <> line)
    write(line)
    :ok
  end

  defp format(value) when is_binary(value) do
    if value =~ ~r/[\s"=]/, do: inspect(value), else: value
  end

  defp format(value) when is_atom(value) or is_number(value), do: format(to_string(value))
  defp format(value), do: format(inspect(value))

  defp write(line) do
    file = path()
    File.mkdir_p!(Path.dirname(file))
    File.chmod(Path.dirname(file), 0o700)

    with {:ok, %{size: size}} when size > @most <- File.stat(file),
         do: File.rename(file, file <> ".1")

    new? = not File.exists?(file)
    File.write!(file, line <> "\n", [:append])
    if new?, do: File.chmod(file, 0o600)
  rescue
    # A log that cannot be written never keeps anyone out.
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
