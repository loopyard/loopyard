defmodule Loopyard.Links do
  @moduledoc """
  Links that work once: the way a first device gets in.

  A link carries a code of 256 random bits. What is kept is a small file
  named by the code's hash (`links/<sha256>.json`, owner-only), saying what
  the link is for and when it runs out. Redeeming renames the file away
  before reading it, so of two devices that try at the same moment exactly
  one gets in.

  | Kind | For | Made by |
  |---|---|---|
  | `owner` | the first person, before anyone is set up | the server at start-up; `loopyard open` or `loopyard server link` |
  | `person` | someone invited | an owner, on the People page |
  | `device` | another device for someone already here | that person; `loopyard open` for the owner back in |
  | `machine` | a runner joining, in place of pasting its token | Machines |
  | `ask` | a device let in by its six digits, on its way to its session | `Loopyard.Pairing` |

  They are files, read from disk each time, so `loopyard open` or `loopyard server link` can
  make one without the running server's help: being able to write in the
  server's home is the proof of owning it.

  Looking at a link (`peek/1`) never uses it up. Mail and chat programs
  open links to preview them; only the form's own button redeems.
  """

  @doc "Make a link's code. `ttl_ms` from now it stops working."
  def mint(kind, attrs \\ %{}, ttl_ms)
      when kind in ["owner", "person", "device", "machine", "ask"] do
    # Each new link clears away the ones that ran out, so the folder holds
    # only what still works however long the server stays up.
    sweep()
    code = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    record =
      attrs
      |> Map.new(fn {key, value} -> {to_string(key), value} end)
      |> Map.merge(%{"kind" => kind, "expires_at" => Loopyard.now() + ttl_ms})

    Loopyard.write_private!(file(code), Jason.encode_to_iodata!(record))
    code
  end

  @doc "What a link is for, without using it: `{:ok, map}` or `:error` if spent, unknown or run out."
  def peek(code) do
    with true <- well_formed?(code),
         {:ok, json} <- File.read(file(code)),
         {:ok, %{"expires_at" => expires} = record} <- Jason.decode(json),
         true <- expires > Loopyard.now() do
      {:ok, record}
    else
      _ -> :error
    end
  end

  @doc "Use a link up. Exactly one caller gets `{:ok, map}`; everyone after gets `:error`."
  def redeem(code) do
    claimed = file(code) <> ".used-" <> Loopyard.new_id()

    with {:ok, record} <- peek(code),
         :ok <- File.rename(file(code), claimed) do
      File.rm(claimed)
      {:ok, record}
    else
      _ -> :error
    end
  end

  @doc "Cancel a link that has not been used."
  def cancel(code), do: if(well_formed?(code), do: File.rm(file(code)))

  @doc "Remove links that have run out. Called at start-up and as each link is made."
  def sweep do
    with {:ok, names} <- File.ls(dir()) do
      for name <- names, path = Path.join(dir(), name) do
        # Only a link that says it ran out goes: one that cannot be read
        # may be another process's, half written.
        with {:ok, json} <- File.read(path),
             {:ok, %{"expires_at" => expires}} <- Jason.decode(json),
             true <- expires <= Loopyard.now() do
          File.rm(path)
        end
      end
    end

    :ok
  end

  defp dir, do: Loopyard.path("links")

  defp file(code),
    do: Path.join(dir(), Base.encode16(:crypto.hash(:sha256, code), case: :lower) <> ".json")

  defp well_formed?(code), do: is_binary(code) and code =~ ~r/\A[A-Za-z0-9_-]{40,60}\z/
end
