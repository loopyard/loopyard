defmodule LoopyardRunner.ToolsAntigravityTest do
  use ExUnit.Case, async: false

  alias LoopyardRunner.Tools
  alias LoopyardRunner.Tools.Antigravity

  setup do
    keys = [:tools_dir, :antigravity_manifests, :antigravity_releases, :antigravity_signed]
    was = for k <- keys, do: {k, Application.fetch_env(:loopyard_runner, k)}
    root = Path.join(System.tmp_dir!(), "agy-tools-#{System.unique_integer([:positive])}")
    dir = Path.join(root, "tools")
    File.mkdir_p!(dir)
    Application.put_env(:loopyard_runner, :tools_dir, dir)
    Application.put_env(:loopyard_runner, :antigravity_manifests, "file://#{root}/manifests")
    Application.put_env(:loopyard_runner, :antigravity_releases, "file://#{root}/releases")
    Application.put_env(:loopyard_runner, :antigravity_signed, false)

    on_exit(fn ->
      for {k, v} <- was do
        case v do
          {:ok, v} -> Application.put_env(:loopyard_runner, k, v)
          :error -> Application.delete_env(:loopyard_runner, k)
        end
      end

      File.rm_rf!(root)
    end)

    {:ok, root: root, dir: dir}
  end

  # A release as Google packs it, on GitHub, and named the newest when asked.
  defp publish(root, version, opts \\ []) do
    {:ok, os, arch} = Tools.os_arch()
    name = "agy_cli_#{if os == "darwin", do: "mac", else: os}_#{arch}.tar.gz"
    folder = Path.join([root, "releases", version])
    File.mkdir_p!(folder)
    File.write!(Path.join(folder, "antigravity"), "#!/bin/sh\necho #{version}\n")
    File.chmod!(Path.join(folder, "antigravity"), 0o755)
    tarball = Path.join(folder, name)
    {_, 0} = System.cmd("tar", ["czf", tarball, "-C", folder, "antigravity"])

    if opts[:newest] do
      sum = :crypto.hash(:sha512, File.read!(tarball)) |> Base.encode16(case: :lower)
      File.mkdir_p!(Path.join(root, "manifests"))
      arch = if arch == "x64", do: "amd64", else: arch

      File.write!(
        Path.join([root, "manifests", "#{os}_#{arch}.json"]),
        JSON.encode!(%{
          "version" => version,
          "url" => "file://" <> tarball,
          "sha512" => opts[:sum] || sum
        })
      )
    end
  end

  test "the newest is learned from Google's list, checked and kept as Loopyard's own", ctx do
    publish(ctx.root, "1.6.5", newest: true)
    assert Antigravity.release() == {:ok, "1.6.5"}
    assert {:ok, path} = Tools.install("gemini", nil, fn _ -> :ok end)
    assert path == Path.join([ctx.dir, "agy", "1.6.5", "agy"])
    assert Tools.find("agy", "1.6.5") == path
    assert Antigravity.runs?(path)
    # Only the program is left there.
    assert File.ls!(Path.dirname(path)) == ["agy"]
  end

  test "the version every node runs is had after a newer one is out", ctx do
    publish(ctx.root, "1.6.4")
    publish(ctx.root, "1.6.5", newest: true)
    assert {:ok, path} = Tools.install("agy", "1.6.4", fn _ -> :ok end)
    assert File.read!(path) =~ "1.6.4"
    assert {:error, text} = Tools.install("agy", "1.0.0", fn _ -> :ok end)
    assert is_binary(text)
  end

  test "a download that is not what Google published is not kept", ctx do
    publish(ctx.root, "1.6.5", newest: true, sum: String.duplicate("0", 128))
    assert {:error, text} = Tools.install("agy", "1.6.5", fn _ -> :ok end)
    assert text =~ "did not match"
    assert Antigravity.versions() == []
    assert File.ls!(Path.join(ctx.dir, "agy")) == []
  end

  if :os.type() == {:unix, :darwin} do
    test "on a Mac, one without Google's signature is not kept", ctx do
      Application.put_env(:loopyard_runner, :antigravity_signed, true)
      publish(ctx.root, "1.6.4")
      assert {:error, text} = Tools.install("agy", "1.6.4", fn _ -> :ok end)
      assert text =~ "did not match"
    end
  end

  test "with Google out of reach, that is what is said" do
    Application.put_env(:loopyard_runner, :antigravity_manifests, "http://127.0.0.1:9/nowhere")
    assert {:error, text} = Tools.install("agy", nil, fn _ -> :ok end)
    assert text =~ "did not answer"
  end
end
