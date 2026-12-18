defmodule LoopyardRunner.Outbox do
  @moduledoc "Files explicitly staged for this agent's chat by its MCP client."
  @max 30_000_000

  def new do
    dir =
      Path.join(
        System.tmp_dir!(),
        "loopyard-" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
      )

    with :ok <- File.mkdir(dir), :ok <- File.chmod(dir, 0o700), do: {:ok, dir}
  end

  def attach(dir, nil, _ask),
    do: {:ok, "Save the finished file in #{dir} and call attach_file again with its filename."}

  def attach(dir, name, ask) do
    with true <- valid?(name),
         {:ok, %{type: :directory}} <- File.lstat(dir),
         path = Path.join(dir, name),
         {:ok, %{type: :regular, size: size, links: 1}} when size in 1..@max <- File.lstat(path),
         {:ok, bytes} when is_binary(bytes) and byte_size(bytes) == size <-
           File.open(path, [:read, :binary], &IO.binread(&1, size + 1)) do
      ask.({:propose, %{"kind" => "attachment", "name" => name, "data" => Base.encode64(bytes)}})
    else
      _ -> {:error, "Save a regular file of up to 30 MB in #{dir} and pass only its filename."}
    end
  end

  def valid?(name),
    do:
      is_binary(name) and byte_size(name) in 1..255 and String.valid?(name) and
        not String.starts_with?(name, ".") and not Regex.match?(~r/[[:cntrl:]\\\/]/u, name)
end
