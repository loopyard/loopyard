defmodule LoopyardRunner.CLITest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.CLI

  @path ["--path", System.tmp_dir!()]

  test "a runner is told where its server is and what to call the machine" do
    assert {:ok, opts} =
             CLI.parse(~w(--url http://10.0.0.5:4040 --name studio --home /tmp/r) ++ @path)

    assert opts[:url] == "http://10.0.0.5:4040"
    assert opts[:name] == "studio"
    assert opts[:home] == "/tmp/r"
  end

  test "without an address there is nothing to dial" do
    assert {:error, text} = CLI.parse(~w(--name studio))
    assert text =~ "--url"
    assert {:error, _} = CLI.parse(~w(--url studio.local:4040))
  end

  test "the join token is never an argument" do
    assert {:error, text} = CLI.parse(~w(--url http://10.0.0.5:4040 --token abc))
    assert text =~ "--token"
  end

  test "a word that is not a flag is refused, not ignored" do
    assert {:error, text} = CLI.parse(~w(--url http://10.0.0.5:4040 studio))
    assert text =~ "studio"
  end

  test "without a --path it does not start, and says what to give" do
    assert {:error, text} = CLI.parse(~w(--url http://10.0.0.5:4040))
    assert text =~ "--path ~/Projects" and text =~ "--path / for the whole machine"
  end

  test "each --path is made real and must be a folder that exists" do
    dir = Path.join(System.tmp_dir!(), "runner-cli-path-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "a"))
    File.mkdir_p!(Path.join(dir, "b"))
    on_exit(fn -> File.rm_rf(dir) end)
    url = ~w(--url http://10.0.0.5:4040)

    assert {:ok, opts} =
             CLI.parse(url ++ ["--path", Path.join(dir, "a"), "--path", Path.join(dir, "b/../b")])

    assert opts[:path] == Enum.map(["a", "b"], &LoopyardRunner.Roots.real(Path.join(dir, &1)))
    assert {:error, text} = CLI.parse(url ++ ["--path", Path.join(dir, "c")])
    assert text =~ "no such folder"
  end

  test "a token file that is missing or empty says so" do
    dir = Path.join(System.tmp_dir!(), "runner-cli-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    empty = Path.join(dir, "empty")
    File.write!(empty, "\n")

    url = ~w(--url http://127.0.0.1:1) ++ @path
    assert {:error, text} = CLI.start(url ++ ["--token-file", Path.join(dir, "nowhere")])
    assert text =~ "Cannot read"
    assert {:error, text} = CLI.start(url ++ ["--token-file", empty])
    assert text =~ "is empty"
  end
end
