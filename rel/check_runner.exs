# Run against the actual release. Mix tests alone cannot check packed stdio.
# No server, account, or network is needed.
defmodule CheckRunner do
  def run(exe) do
    home =
      Path.join(
        System.tmp_dir!(),
        "loopyard-check-" <> Base.url_encode64(:crypto.strong_rand_bytes(12))
      )

    File.mkdir!(home)

    try do
      check(exe, home, ["mcp", "--home", home, "--agent", "check.1"], fn port ->
        for id <- ["“Café” → 🚀", 2] do
          send_line(port, %{jsonrpc: "2.0", method: "ping", id: id})
          %{"id" => ^id, "result" => %{}} = line(port)
        end
      end)

      shot = "Inbox 📨.png"

      data =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

      File.write!(Path.join(home, shot), Base.decode64!(data))
      fixture = Path.expand("../test/support/fake_codex_image", __DIR__)

      check(
        exe,
        home,
        ["acp", "--cwd", home, "--", "/bin/sh", fixture, "missing.png", shot],
        fn port ->
          send_line(port, %{type: "user", message: %{content: "Show both images"}})
          %{"tool_use_id" => "shot-missing.png", "is_error" => true} = result(port)
          id = "shot-" <> shot

          %{
            "tool_use_id" => ^id,
            "is_error" => false,
            "content" => [
              %{"type" => "image", "source" => %{"media_type" => "image/png", "data" => ^data}}
            ]
          } = result(port)
        end
      )

      IO.puts("Packed runner passed Unicode, follow-up and screenshot checks.")
    after
      File.rm_rf!(home)
    end
  end

  defp check(exe, home, [mode | _] = args, fun) do
    dir = String.to_charlist(home)

    port =
      Port.open(
        {:spawn_executable, String.to_charlist(Path.expand(exe))},
        [
          :binary,
          :exit_status,
          {:line, 65536},
          {:args, Enum.map(["runner" | args], &String.to_charlist/1)},
          {:env, [{~c"HOME", dir}, {~c"XDG_DATA_HOME", dir}]}
        ]
      )

    try do
      fun.(port)
    rescue
      e -> raise "Packed runner #{mode} failed: #{Exception.message(e)}"
    after
      if Port.info(port), do: Port.close(port)
    end
  end

  defp send_line(port, message), do: Port.command(port, [JSON.encode!(message), "\n"])

  defp line(port) do
    receive do
      {^port, {:data, {:eol, text}}} -> JSON.decode!(text)
      {^port, other} -> raise "unexpected runner event #{inspect(other, printable_limit: 100)}"
    after
      30_000 -> raise "no response in 30 seconds"
    end
  end

  defp result(port) do
    case line(port) do
      %{"type" => "user", "message" => %{"content" => [block]}} -> block
      %{"type" => type} when type in ["system", "assistant"] -> result(port)
    end
  end
end

[exe] = System.argv()
CheckRunner.run(exe)
