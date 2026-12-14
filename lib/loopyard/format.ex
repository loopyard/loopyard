defmodule Loopyard.Format do
  @moduledoc """
  The shape of what is kept in the home folder, as a number in its `format`
  file, and the steps that bring an older home up to this build's shape.

  The server runs `upgrade/1` before anything reads the home. A home with no
  `format` file is format 1. A home written by a newer build is refused, so
  an older build never reads records it does not understand.

  To change the shape of a record: add a function to `steps/0`. The first
  step takes a home from format 1 to 2, the second from 2 to 3, and so on, so
  steps are only ever added at the end and never edited once released. A step
  is given the home's path, changes the files there, and returns `:ok` or
  `{:error, text}`. It must be safe to run again on a home it has already
  half changed: the number is written only after a step finishes.
  """

  @file_name "format"

  @doc "The steps, oldest first. Step n takes a home from format n to n + 1."
  def steps,
    do: [&Loopyard.Format.PeopleAreTheirIds.run/1, &Loopyard.Format.PassesAreWorkedOut.run/1]

  @doc "The format this build reads and writes."
  def current(steps \\ steps()), do: 1 + length(steps)

  @doc "The format of the home at `home`."
  def of(home) do
    with {:ok, text} <- File.read(Path.join(home, @file_name)),
         {n, ""} when n > 0 <- Integer.parse(String.trim(text)) do
      n
    else
      _ -> 1
    end
  end

  @doc "Bring `home` up to this build's format, one step at a time."
  def upgrade(home, steps \\ steps()) do
    at = of(home)
    current = current(steps)

    cond do
      at > current ->
        {:error,
         "#{home} was written by a newer Loopyard (format #{at}; this one reads up to #{current}). Install the newer Loopyard, or choose another folder with --home."}

      true ->
        steps
        |> Enum.drop(at - 1)
        |> Enum.with_index(at + 1)
        |> Enum.reduce_while(stamp(home, at), fn {step, to}, :ok ->
          case step.(home) do
            :ok ->
              {:cont, stamp(home, to)}

            {:error, text} ->
              {:halt,
               {:error,
                "Could not bring #{home} up to format #{to}: #{text} Nothing was started."}}
          end
        end)
    end
  end

  defp stamp(home, n) do
    Loopyard.write_private!(Path.join(home, @file_name), "#{n}\n")
  end
end
