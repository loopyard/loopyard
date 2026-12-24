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
      ids = ["“Café” → 🚀", 2]

      File.write!(
        Path.join(home, "requests"),
        Enum.map(ids, fn id -> [JSON.encode!(%{jsonrpc: "2.0", method: "ping", id: id}), "\n"] end)
      )

      replies = check(exe, home, ["mcp", "--home", home, "--agent", "check.1"])
      expected = for id <- ids, do: %{"id" => id, "result" => %{}, "jsonrpc" => "2.0"}
      ^expected = replies

      # It ran on the boot layer: the two layers packed in the program were
      # taken into its store, and run from there.
      [_, _] = Path.wildcard(Path.join([home, "layers", "bundles", "*"]))

      # How long a tool starts and answers, as every agent's does: the
      # layers are on disk now, so this is the hot path.
      times =
        for _ <- 1..5 do
          {us, ^expected} =
            :timer.tc(fn -> check(exe, home, ["mcp", "--home", home, "--agent", "check.1"]) end)

          div(us, 1000)
        end

      IO.puts("Packed runner mcp: started, answered and ended in #{Enum.join(times, ", ")} ms")

      shot = "Inbox 📨.png"

      data =
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="

      File.write!(Path.join(home, shot), Base.decode64!(data))
      File.cp!(Path.join(home, shot), Path.join(home, "generated.png"))
      fixture = Path.expand("../test/support/fake_codex_image", __DIR__)

      events =
        check(exe, home, ["acp", "--cwd", home, "--", "/bin/sh", fixture, "missing.png", shot])

      results = for %{"type" => "user", "message" => %{"content" => [block]}} <- events, do: block
      id = "shot-" <> shot

      image = %{
        "type" => "image",
        "source" => %{"type" => "base64", "media_type" => "image/png", "data" => data}
      }

      [
        %{"tool_use_id" => "shot-missing.png", "is_error" => true},
        %{"tool_use_id" => ^id, "is_error" => false, "content" => [^image]},
        %{
          "tool_use_id" => "draw",
          "is_error" => false,
          "content" => [%{"type" => "text"}, ^image]
        }
      ] = results

      %{"type" => "result"} = List.last(events)

      IO.puts("Packed runner passed Unicode, follow-up and screenshot checks.")
    after
      File.rm_rf!(home)
    end
  end

  defp check(exe, home, [mode | _] = args) do
    dir = String.to_charlist(home)

    # Give MCP finite input and let the ACP fixture exit after its last
    # event. Both processes must exit before their unpacked files go away.
    {command, flags} =
      case mode do
        "mcp" ->
          {"/bin/sh",
           ["-c", ~s(exec "$@" < "$HOME/requests"), "check", Path.expand(exe), "runner" | args]}

        "acp" ->
          {Path.expand(exe), ["runner" | args]}
      end

    port =
      Port.open(
        {:spawn_executable, String.to_charlist(command)},
        [
          :binary,
          :exit_status,
          {:line, 65536},
          {:args, Enum.map(flags, &String.to_charlist/1)},
          {:env, [{~c"LOOPYARD_CHECK_ONCE", ~c"1"}, {~c"HOME", dir}, {~c"XDG_DATA_HOME", dir}]}
        ]
      )

    try do
      if mode == "acp" do
        Port.command(port, [
          JSON.encode!(%{type: "user", message: %{content: "Show both images"}}),
          "\n"
        ])
      end

      collect(port, [])
    rescue
      e -> raise "Packed runner #{mode} failed: #{Exception.message(e)}"
    after
      if Port.info(port), do: Port.close(port)
    end
  end

  defp collect(port, acc) when length(acc) < 50 do
    receive do
      {^port, {:data, {:eol, text}}} -> collect(port, [JSON.decode!(text) | acc])
      {^port, {:exit_status, 0}} -> Enum.reverse(acc)
      {^port, other} -> raise "unexpected runner event #{inspect(other, printable_limit: 100)}"
    after
      30_000 -> raise "no response in 30 seconds"
    end
  end
end

[exe, release] = System.argv()
CheckRunner.run(exe)

# The server's own part: colouring code compiles as it runs, and macOS kills
# a signed runtime that may not (`rel/macos/runtime.entitlements`).
code = ~S|{:ok, _} = Application.ensure_all_started(:lumis)
{:safe, html} = Loopyard.Code.html("a = 1", "elixir")
true = html =~ "l-number"|

{_, 0} = System.cmd(Path.expand(release), ["eval", code])
IO.puts("Packed server coloured code.")
