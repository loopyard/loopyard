defmodule Loopyard.Format.PassesAreWorkedOut do
  @moduledoc """
  Format 2 to 3: nothing is kept of a pass any more.

  The app's pass is worked out from the server's key, the device and the
  copy of the app (`Loopyard.People.pass_for/1`). Passes were once made up
  and kept, hashed, in `passes/`; and there was once a password, in
  `password`. Neither is read by anything now, so both are removed.

  A copy of the app still holding a pass of an older kind is not signed in
  by it: it asks to be allowed again, once.
  """

  @doc "The files it removes."
  def touches, do: ["passes", "password"]

  @doc "Remove what was kept of passes and the password from the home at `home`."
  def run(home) do
    with {:ok, _} <- File.rm_rf(Path.join(home, "passes")),
         :ok <- gone(File.rm(Path.join(home, "password"))) do
      :ok
    else
      {:error, reason, file} ->
        {:error, "#{file} could not be removed (#{inspect(reason)})."}

      {:error, reason} ->
        {:error, "the old password file could not be removed (#{inspect(reason)})."}
    end
  end

  defp gone(:ok), do: :ok
  defp gone({:error, :enoent}), do: :ok
  defp gone(error), do: error
end
