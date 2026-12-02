defmodule Loopyard.Password do
  @moduledoc """
  The one password in front of every page. Loopyard holds the accounts' tokens
  and starts programs on this machine, so it does not listen beyond this
  machine without one.

  It is kept in the home as a salted, stretched hash, never as typed, and is
  read on each request, so `loopyard server password` takes effect on a server
  that is already running.
  """

  @rounds 200_000
  @shortest 8

  def file, do: Loopyard.path("password")

  def set?, do: match?({:ok, _}, record())

  @doc "Whether `password` may be used: long enough to be worth asking for."
  def acceptable(password) when is_binary(password) do
    if String.length(password) >= @shortest,
      do: :ok,
      else: {:error, "A password needs at least #{@shortest} characters."}
  end

  def set(password) do
    with :ok <- acceptable(password) do
      salt = :crypto.strong_rand_bytes(16)

      record =
        Enum.join(
          ["pbkdf2-sha256", @rounds, enc(salt), enc(stretch(password, salt, @rounds))],
          ":"
        )

      Loopyard.write_private!(file(), record)
    end
  end

  def clear, do: File.rm(file())

  @doc "Whether `password` is the one that was set."
  def check(password) when is_binary(password) do
    case record() do
      {:ok, record} ->
        # Stretching costs a fifth of a second on purpose. A password that has
        # been checked once is remembered (as a digest, in memory only) so that
        # a page with twenty pictures does not pay it twenty times.
        digest = :crypto.hash(:sha256, [record, 0, password])

        cond do
          known?(digest) -> true
          verify(record, password) -> :persistent_term.put(__MODULE__, digest) == :ok
          true -> false
        end

      :none ->
        false
    end
  end

  def check(_), do: false

  defp record do
    case File.read(file()) do
      {:ok, text} when text != "" -> {:ok, String.trim(text)}
      _ -> :none
    end
  end

  defp known?(digest) do
    case :persistent_term.get(__MODULE__, nil) do
      known when is_binary(known) -> Plug.Crypto.secure_compare(known, digest)
      _ -> false
    end
  end

  defp verify(record, password) do
    with ["pbkdf2-sha256", rounds, salt, hash] <- String.split(record, ":"),
         {rounds, ""} <- Integer.parse(rounds),
         {:ok, salt} <- Base.decode64(salt),
         {:ok, hash} <- Base.decode64(hash) do
      Plug.Crypto.secure_compare(stretch(password, salt, rounds), hash)
    else
      _ -> false
    end
  end

  defp stretch(password, salt, rounds),
    do: :crypto.pbkdf2_hmac(:sha256, password, salt, rounds, 32)

  defp enc(bytes), do: Base.encode64(bytes)
end
