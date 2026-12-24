defmodule LoopyardRunner.ToolsTest do
  use ExUnit.Case, async: false

  alias LoopyardRunner.Tools

  setup do
    dir = Path.join(System.tmp_dir!(), "ly-tools-#{System.unique_integer([:positive])}")
    # Claude Code's own builds, as its updater keeps them: a scratch folder.
    own = dir <> "-claude-own"
    File.mkdir_p!(own)

    was =
      for k <- [:tools_dir, :claude_versions_dir, :claude_releases, :node_dist],
          do: {k, Application.get_env(:loopyard_runner, k)}

    Application.put_env(:loopyard_runner, :tools_dir, dir)
    Application.put_env(:loopyard_runner, :claude_versions_dir, own)
    # Nothing here reaches nodejs.org: a Node is never really fetched.
    Application.put_env(:loopyard_runner, :node_dist, "http://127.0.0.1:9/nowhere")

    on_exit(fn ->
      for {k, v} <- was,
          do:
            if(v,
              do: Application.put_env(:loopyard_runner, k, v),
              else: Application.delete_env(:loopyard_runner, k)
            )

      File.rm_rf!(dir)
      File.rm_rf!(own)
    end)

    %{dir: dir, own: own}
  end

  defp codex(dir, version) do
    bin = Path.join([dir, "codex-acp", version, "node_modules", ".bin"])
    File.mkdir_p!(bin)
    File.write!(Path.join(bin, "codex-acp"), "#!/bin/sh\n")
    File.chmod!(Path.join(bin, "codex-acp"), 0o755)
    Path.join(bin, "codex-acp")
  end

  test "versions are kept side by side, newest first, and found by number", %{dir: dir} do
    old = codex(dir, "2.9.0")
    new = codex(dir, "2.16.0")
    # A half-done install is not a version.
    File.mkdir_p!(Path.join([dir, "codex-acp", "2.17.0.part"]))

    assert Tools.versions("codex-acp") == [{"2.16.0", new}, {"2.9.0", old}]
    assert Tools.find("codex-acp") == new
    assert Tools.find("codex-acp", "2.9.0") == old
    assert Tools.find("codex-acp", "1.0.0") == nil
    assert %{"codex-acp" => %{"2.16.0" => ^new, "2.9.0" => ^old}} = Tools.installed()
  end

  test "a version here is used as it is, not installed again", %{dir: dir} do
    path = codex(dir, "2.16.0")
    assert {:ok, ^path} = Tools.ensure("codex", "2.16.0", fn _ -> flunk("installed again") end)
  end

  test "Claude Code kept by Loopyard is found by its version", %{dir: dir} do
    claude = Path.join([dir, "claude", "2.1.340", "claude"])
    File.mkdir_p!(Path.dirname(claude))
    File.write!(claude, "#!/bin/sh\n")
    assert Tools.find("claude", "2.1.340") == claude
  end

  test "versions compare as versions, not as text" do
    assert Tools.compare("2.16.0", "2.9.0") == :gt
    assert Tools.compare("2.1.9", "2.1.10") == :lt
  end

  test "only Claude Code and Codex are installed" do
    assert {:error, _} = Tools.ensure("vim", nil, fn _ -> :ok end)
    assert {:error, _} = Tools.install("claude", "not-a-version", fn _ -> :ok end)
  end

  # --- a release server, as Claude Code's: a manifest with checksums ---

  defp releases(dir, version, bytes, opts \\ []) do
    {:ok, os, arch} = Tools.os_arch()
    root = Path.join(dir <> "-releases", version)
    File.mkdir_p!(Path.join(root, "#{os}-#{arch}"))
    served = Keyword.get(opts, :served, bytes)
    File.write!(Path.join([root, "#{os}-#{arch}", "claude"]), served)
    sum = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

    File.write!(
      Path.join(root, "manifest.json"),
      JSON.encode!(%{"platforms" => %{"#{os}-#{arch}" => %{"checksum" => sum}}})
    )

    Application.put_env(:loopyard_runner, :claude_releases, "file://" <> Path.dirname(root))
    on_exit(fn -> File.rm_rf!(dir <> "-releases") end)
  end

  test "a Claude Code version is fetched beside the others, checked against its checksum", %{
    dir: dir
  } do
    releases(dir, "2.1.400", "#!/bin/sh\necho 2.1.400\n")
    assert {:ok, path} = Tools.install("claude", "2.1.400", fn _ -> :ok end)
    assert path == Path.join([dir, "claude", "2.1.400", "claude"])
    assert File.read!(path) =~ "2.1.400"
    assert Tools.find("claude", "2.1.400") == path
  end

  test "the newest Claude Code is learned as Anthropic's installer learns it, and fetched as Loopyard's own",
       %{dir: dir} do
    releases(dir, "2.1.354", "#!/bin/sh\necho 2.1.354\n")
    File.write!(Path.join(dir <> "-releases", "latest"), "2.1.354\n")
    assert LoopyardRunner.Tools.Claude.latest() == {:ok, "2.1.354"}
    assert {:ok, path} = Tools.install("claude", nil, fn _ -> :ok end)
    assert path == Path.join([dir, "claude", "2.1.354", "claude"])
    # Loopyard's own build comes before any `claude` on the PATH.
    assert Tools.find("claude") == path
  end

  test "a download cut short is not kept, and nothing is written over", %{dir: dir} do
    # 2.1.300 is here and works; 2.1.400 comes down short.
    old = Path.join([dir, "claude", "2.1.300", "claude"])
    File.mkdir_p!(Path.dirname(old))
    File.write!(old, "good")
    releases(dir, "2.1.400", "the whole build", served: "the whole")

    assert {:error, text} = Tools.install("claude", "2.1.400", fn _ -> :ok end)
    assert text =~ "incomplete"
    assert Tools.find("claude", "2.1.400") == nil
    assert File.read!(old) == "good"
    # No half-done folder is left beside them.
    assert File.ls!(Path.join(dir, "claude")) == ["2.1.300"]
  end

  test "no network to the release server is said as that, not as a missing release", %{dir: dir} do
    Application.put_env(:loopyard_runner, :claude_releases, "http://127.0.0.1:9/nowhere")
    assert {:error, text} = Tools.install("claude", "2.1.400", fn _ -> :ok end)
    assert text =~ "could not be reached"
    refute File.exists?(Path.join([dir, "claude", "2.1.400"]))
  end

  test "a folder it may not write in is said, not raised", %{dir: dir} do
    releases(dir, "2.1.400", "build")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o500)
    on_exit(fn -> File.chmod(dir, 0o700) end)
    assert {:error, text} = Tools.install("claude", "2.1.400", fn _ -> :ok end)
    assert text =~ "Claude Code 2.1.400 could not be installed"
  end

  test "a disk without room is said before anything is fetched" do
    assert {:error, text} = Tools.room(1_000_000_000)
    assert text =~ "disk is full"
    assert Tools.room(1) == :ok
  end

  test "two installs of one version at once: the first to finish stays, the other is let go",
       %{dir: dir} do
    target = Path.join([dir, "codex-acp", "2.16.1"])
    ready? = &File.exists?(Path.join(&1, "program"))
    a = Tools.part(target)
    b = Tools.part(target)
    assert a != b
    File.write!(Path.join(a, "program"), "a")
    File.write!(Path.join(b, "program"), "b")

    assert :ok = Tools.settle(a, target, ready?)
    assert :ok = Tools.settle(b, target, ready?)
    assert File.read!(Path.join(target, "program")) == "a"
    assert File.ls!(Path.dirname(target)) == ["2.16.1"]
  end

  test "Claude Code's builds are kept where its updater cannot take them", %{dir: dir, own: own} do
    for v <- ~w(2.1.300 2.1.346), do: File.write!(Path.join(own, v), "build #{v}")

    Tools.keep()
    kept = Path.join([dir, "claude", "2.1.300", "claude"])
    assert File.read!(kept) == "build 2.1.300"
    # The same file, not a copy.
    assert File.stat!(kept).inode == File.stat!(Path.join(own, "2.1.300")).inode

    # Its updater lets 2.1.300 go: an agent pinned there still has it.
    File.rm!(Path.join(own, "2.1.300"))
    assert Tools.find("claude", "2.1.300") == kept
    assert Tools.version_of(kept) == {"claude", "2.1.300"}
    assert Tools.version_of(Path.join(own, "2.1.346")) == {"claude", "2.1.346"}
  end

  test "of the builds only Loopyard still has, the newest few stay", %{dir: dir} do
    for v <- ~w(2.1.1 2.1.2 2.1.3 2.1.4 2.1.5) do
      path = Path.join([dir, "claude", v, "claude"])
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, v)
    end

    Tools.keep()
    assert Enum.sort(File.ls!(Path.join(dir, "claude"))) == ~w(2.1.3 2.1.4 2.1.5)
  end

  # --- Codex, its Node and npm, as stand-ins ---

  # A folder of stand-in programs, first on the PATH.
  defp bin(dir, programs) do
    path = Path.join(dir <> "-bin", "bin")
    File.mkdir_p!(path)

    for {name, script} <- programs do
      File.write!(Path.join(path, name), "#!/bin/sh\n" <> script)
      File.chmod!(Path.join(path, name), 0o755)
    end

    was = System.get_env("PATH")
    System.put_env("PATH", path <> ":" <> was)

    on_exit(fn ->
      System.put_env("PATH", was)
      File.rm_rf!(dir <> "-bin")
    end)

    path
  end

  # npm as Codex's install uses it: `view` says the version, `install
  # --prefix DIR PKG` lays out its program.
  @npm ~S"""
  case "$1" in
    view) [ -n "$NPM_OFFLINE" ] && { echo "npm error code ENOTFOUND" >&2; exit 1; }; echo 2.16.1 ;;
    install)
      [ -n "$NPM_OFFLINE" ] && exit 1
      prefix="$6"
      mkdir -p "$prefix/node_modules/.bin"
      printf '#!/bin/sh\necho codex\n' > "$prefix/node_modules/.bin/codex-acp"
      chmod +x "$prefix/node_modules/.bin/codex-acp" ;;
  esac
  """

  test "Codex installs with the machine's Node when it is new enough", %{dir: dir} do
    bin(dir, [{"node", "echo v22.1.0"}, {"npm", @npm}])
    assert {:ok, program} = Tools.ensure("codex", nil, fn _ -> :ok end)
    assert program == Path.join([dir, "codex-acp", "2.16.1", "node_modules", ".bin", "codex-acp"])
    assert [{"PATH", path}] = Tools.run_env("codex-acp")
    refute String.starts_with?(path, Tools.node_bin())
  end

  test "what npm says of itself around the version is not taken for the version", %{dir: dir} do
    # As npm really does it when a newer npm is out: its notice comes on
    # stderr after the answer (found in a real run: "npm notice is not a
    # version" stopped an update).
    noisy =
      String.replace(
        @npm,
        "echo 2.16.1 ;;",
        ~S(echo "npm warn Unknown user config"; echo 2.16.1; ) <>
          ~S(echo "npm notice" >&2; echo "npm notice New minor version of npm available! 11.6.2 -> 11.7.0" >&2 ;;)
      )

    bin(dir, [{"node", "echo v22.1.0"}, {"npm", noisy}])
    assert {:ok, program} = Tools.ensure("codex", nil, fn _ -> :ok end)
    assert program == Path.join([dir, "codex-acp", "2.16.1", "node_modules", ".bin", "codex-acp"])

    # With no version among its lines, npm's own words are still not it.
    bin(dir, [
      {"node", "echo v22.1.0"},
      {"npm", ~S(echo "npm notice" >&2; echo "npm notice hello" >&2)}
    ])

    assert {:error, text} = Tools.ensure("codex", "9.9.9", fn _ -> :ok end)
    refute text =~ "npm notice"
  end

  test "an old Node on the machine is passed over for Loopyard's own", %{dir: dir} do
    bin(dir, [{"node", "echo v16.20.0"}, {"npm", "exit 99"}])
    # Loopyard's own Node, fetched earlier.
    own = Path.join([dir, "node", "bin"])
    File.mkdir_p!(own)
    File.write!(Path.join(own, "node"), "#!/bin/sh\necho v22.1.0\n")
    File.write!(Path.join(own, "npm"), "#!/bin/sh\n" <> @npm)
    for f <- ~w(node npm), do: File.chmod!(Path.join(own, f), 0o755)

    assert {:ok, _program} = Tools.ensure("codex", nil, fn _ -> :ok end)
    # And it runs with that Node first.
    assert [{"PATH", path}] = Tools.run_env("codex-acp")
    assert String.starts_with?(path, own <> ":")
  end

  test "no network to npm is said as that", %{dir: dir} do
    bin(dir, [{"node", "echo v22.1.0"}, {"npm", @npm}])
    System.put_env("NPM_OFFLINE", "1")
    on_exit(fn -> System.delete_env("NPM_OFFLINE") end)
    assert {:error, text} = Tools.ensure("codex", nil, fn _ -> :ok end)
    assert text =~ "could not be reached"
    assert Tools.versions("codex-acp") == []
  end

  test "an agent that cannot be had here ends as unavailable, not as a broken version",
       %{dir: dir} do
    bin(dir, [{"node", "echo v22.1.0"}, {"npm", @npm}])
    System.put_env("NPM_OFFLINE", "1")
    on_exit(fn -> System.delete_env("NPM_OFFLINE") end)

    err =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        assert LoopyardRunner.Acp.main(["--agent-version", "2.16.1", "--", "codex-acp"]) == 69
      end)

    assert err =~ "could not be reached"
  end

  test "the version an agent runs is said first, on stderr", %{dir: dir} do
    codex(dir, "2.16.1")
    # Run as the agent: it ends at once, having said nothing.
    err =
      ExUnit.CaptureIO.capture_io(:stderr, fn ->
        LoopyardRunner.Acp.main(["--agent-version", "2.16.1", "--cwd", dir, "--", "codex-acp"])
      end)

    assert err =~ "Running codex-acp 2.16.1."
  end

  test "an agent that could not sign in ends with its own status" do
    {t, _} = LoopyardRunner.Acp.Translate.start(%{cwd: "/tmp"})

    {t, _} =
      LoopyardRunner.Acp.Translate.from_agent(t, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{"protocolVersion" => 1}
      })

    {_t, out} =
      LoopyardRunner.Acp.Translate.from_agent(t, %{
        "jsonrpc" => "2.0",
        "id" => 2,
        "error" => %{"code" => -32000, "message" => "Authentication required"}
      })

    assert [{:exit, 77, why}] = out
    assert why =~ "could not sign in"
  end

  test "any other session error is the agent's own" do
    {t, _} = LoopyardRunner.Acp.Translate.start(%{cwd: "/tmp"})

    {t, _} =
      LoopyardRunner.Acp.Translate.from_agent(t, %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => %{"protocolVersion" => 1}
      })

    {_t, out} =
      LoopyardRunner.Acp.Translate.from_agent(t, %{
        "jsonrpc" => "2.0",
        "id" => 2,
        "error" => %{"code" => -32603, "message" => "Internal error"}
      })

    assert [{:exit, 1, _}] = out
  end

  # --- what agents need from the machine ---

  test "a Mac without the command line tools says so, and its /usr/bin/git does not count",
       %{dir: dir} do
    missing =
      bin(dir, [
        {"xcode-select",
         "echo 'xcode-select: error: unable to get active developer directory' >&2; exit 2"}
      ])

    Application.put_env(:loopyard_runner, :system, LoopyardRunner.Systems.MacOS)
    Application.put_env(:loopyard_runner, :xcode_select, Path.join(missing, "xcode-select"))
    Application.put_env(:loopyard_runner, :needs_path, "/usr/bin:/bin")

    on_exit(fn ->
      for k <- [:system, :xcode_select, :needs_path],
          do: Application.delete_env(:loopyard_runner, k)
    end)

    assert LoopyardRunner.Needs.report() == %{
             "command-line-tools" => "missing",
             "git" => "missing"
           }

    # With them, the same git is a git.
    File.write!(Path.join(missing, "xcode-select"), "#!/bin/sh\necho /Library\n")
    assert LoopyardRunner.Needs.report() == %{"command-line-tools" => "here", "git" => "here"}

    # A git of its own (Homebrew's) counts without them.
    File.write!(Path.join(missing, "git"), "#!/bin/sh\n")
    File.write!(Path.join(missing, "xcode-select"), "#!/bin/sh\nexit 2\n")
    Application.put_env(:loopyard_runner, :needs_path, missing <> ":/usr/bin")
    assert LoopyardRunner.Needs.report() == %{"command-line-tools" => "missing", "git" => "here"}
  end

  test "each system's profile says the builds that fit it" do
    alias LoopyardRunner.Systems
    assert {"darwin", arch} = Systems.MacOS.platform()
    assert arch in ["arm64", "x64"]
    assert Systems.None.platform() == nil
    assert Systems.None.needs() == []
  end

  # --- what the machine says it has, for its page ---

  test "a version is read wherever it is in the output, not only on the first line", %{dir: dir} do
    bin(dir, [{"claude", "echo 'Warning: a notice first'\necho '2.1.346 (Claude Code)'"}])
    assert LoopyardRunner.OS.version("claude", ["--version"]) == "2.1.346 (Claude Code)"
    assert LoopyardRunner.OS.version_line("Claude Code\n") == "Claude Code"
  end

  test "a claude that prints only its name gives no version", %{dir: dir} do
    bin(dir, [{"claude", "echo 'Claude Code'"}])
    refute LoopyardRunner.OS.version("claude", ["--version"]) =~ ~r/\d+\.\d+\.\d+/
  end

  test "Claude Code absent from the PATH but kept here is found, and said with its version",
       %{dir: dir, own: own} do
    File.write!(Path.join(own, "2.1.346"), "#!/bin/sh\n")
    bin(dir, [])
    Tools.keep()
    assert %{"claude" => %{"2.1.346" => path}} = Tools.installed()
    assert Tools.find("claude", "2.1.346") == path
  end

  # --- what the mothership learns, and Node checked as Claude Code is ---

  test "the newest codex-acp is learned from the npm registry itself", %{dir: dir} do
    registry = dir <> "-npm"
    # A file URL's %2f is read as the folder it names.
    File.mkdir_p!(Path.join(registry, "@agentclientprotocol/codex-acp"))

    File.write!(
      Path.join([registry, "@agentclientprotocol/codex-acp", "latest"]),
      JSON.encode!(%{"name" => "@agentclientprotocol/codex-acp", "version" => "0.9.4"})
    )

    was = Application.get_env(:loopyard_runner, :npm_registry)
    Application.put_env(:loopyard_runner, :npm_registry, "file://" <> registry)

    on_exit(fn ->
      Application.put_env(:loopyard_runner, :npm_registry, was)
      File.rm_rf!(registry)
    end)

    assert LoopyardRunner.Tools.Codex.release() == {:ok, "0.9.4"}
    File.rm_rf!(registry)
    assert {:error, _} = LoopyardRunner.Tools.Codex.release()
  end

  # nodejs.org as it lays a release out: the build, and SHASUMS256.txt.
  defp node_dist(dir, version, opts \\ []) do
    {:ok, os, arch} = Tools.os_arch()
    name = "node-#{version}-#{os}-#{arch}"
    dist = dir <> "-node"
    stage = Path.join(dist, "stage")
    File.mkdir_p!(Path.join([stage, name, "bin"]))
    File.write!(Path.join([stage, name, "bin", "node"]), "#!/bin/sh\necho #{version}\n")
    File.chmod!(Path.join([stage, name, "bin", "node"]), 0o755)
    File.mkdir_p!(Path.join(dist, version))
    tarball = Path.join([dist, version, name <> ".tar.gz"])
    {_, 0} = System.cmd("tar", ["czf", tarball, "-C", stage, name])
    bytes = File.read!(tarball)
    sum = Keyword.get(opts, :sum, :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower))
    File.write!(Path.join([dist, version, "SHASUMS256.txt"]), "#{sum}  #{name}.tar.gz\n")
    Application.put_env(:loopyard_runner, :node_dist, "file://" <> dist)
    on_exit(fn -> File.rm_rf!(dist) end)
  end

  defp own_node(dir, version) do
    bin = Path.join([dir, "node", version, "bin"])
    File.mkdir_p!(bin)
    File.write!(Path.join(bin, "node"), "#!/bin/sh\n")
    File.chmod!(Path.join(bin, "node"), 0o755)
  end

  test "Loopyard's own Node at the version named is fetched, checked against nodejs.org's sums",
       %{dir: dir} do
    own_node(dir, "v22.1.0")
    node_dist(dir, "v24.2.0")
    Tools.follow(%{"node" => "v24.2.0"})

    assert LoopyardRunner.Tools.Codex.node("v24.2.0", fn _ -> :ok end) == :ok
    assert File.read!(Path.join([dir, "node", "v24.2.0", "bin", "node"])) =~ "v24.2.0"
    assert Tools.node_bin() == Path.join([dir, "node", "v24.2.0", "bin"])
    assert %{"node" => ["v24.2.0", "v22.1.0"]} = Tools.report()
  end

  test "a Node whose sum does not match is not kept", %{dir: dir} do
    own_node(dir, "v22.1.0")
    node_dist(dir, "v24.2.0", sum: String.duplicate("0", 64))

    assert {:error, text} = LoopyardRunner.Tools.Codex.node("v24.2.0", fn _ -> :ok end)
    assert text =~ "checksum did not match"
    refute File.exists?(Path.join([dir, "node", "v24.2.0"]))
    assert Tools.node_bin() == Path.join([dir, "node", "v22.1.0", "bin"])
  end

  test "a machine whose own Node Codex uses is left as it is", %{dir: dir} do
    node_dist(dir, "v24.2.0")
    assert LoopyardRunner.Tools.Codex.node("v24.2.0", fn _ -> :ok end) == :ok
    refute File.exists?(Path.join([dir, "node"]))
  end
end
