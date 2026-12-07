defmodule LoopyardRunner.Files do
  @moduledoc """
  Files a person attached to a message, kept on this machine so that what
  runs here can open them later: `<state>/files/<owner>/<name>`.

  The mothership names the owner and the file. Both are checked to be one
  plain name each, so nothing is ever written or removed outside this
  folder.
  """

  @doc "The folder all of them are under; said to the mothership as a fact."
  def dir, do: Path.join(LoopyardRunner.state_dir(), "files")

  @doc "Make an owner's folder, so a program may be pointed at it before it holds anything."
  def home(owner) do
    with {:ok, folder} <- folder(owner), do: File.mkdir_p(folder)
  end

  @doc "Keep `bytes` as `name` for `owner`, replacing a file of that name."
  def put(owner, name, bytes) do
    with {:ok, folder} <- folder(owner),
         true <- plain?(name) || :error,
         :ok <- File.mkdir_p(folder) do
      path = Path.join(folder, name)
      part = path <> ".part"

      with :ok <- File.write(part, bytes), do: File.rename(part, path)
    end
  end

  @doc "Remove one of an owner's files, or with `nil` all of them."
  def drop(owner, nil) do
    with {:ok, folder} <- folder(owner), {:ok, _} <- File.rm_rf(folder), do: :ok
  end

  def drop(owner, name) do
    with {:ok, folder} <- folder(owner), true <- plain?(name) || :error do
      # One that is already gone is removed.
      with {:error, :enoent} <- File.rm(Path.join(folder, name)), do: :ok
    end
  end

  defp folder(owner) do
    if is_binary(owner) and Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z/, owner),
      do: {:ok, Path.join(dir(), owner)},
      else: :error
  end

  # One name in a folder: no way up or down from it, and nothing hidden.
  defp plain?(name) do
    is_binary(name) and name != "" and byte_size(name) <= 255 and String.valid?(name) and
      not String.starts_with?(name, ".") and not String.contains?(name, ["/", "\\", <<0>>])
  end
end
