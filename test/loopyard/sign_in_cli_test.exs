defmodule Loopyard.SignInCLITest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  import Loopyard.Case, only: [eventually: 1]
  alias Loopyard.{Accounts, CodexSignIn, SignIn}
  alias Loopyard.Inference.SignInCLI

  setup do
    on_exit(fn ->
      SignIn.cancel()
      CodexSignIn.cancel()
    end)

    :ok
  end

  test "Phoenix filters both providers' sign-in fields in event logs" do
    for field <- ["key", "token", "code"] do
      assert %{^field => "[FILTERED]"} = Phoenix.Logger.filter_values(%{field => "private"})
    end
  end

  test "a fresh Claude sign-in ignores a previous timeout and never logs split credentials" do
    line = ~S"""
    test "$HOME" = "$CLAUDE_CONFIG_DIR" || exit 2
    test -z "$OPENAI_API_KEY$CLAUDE_CODE_OAUTH_TOKEN" || exit 3
    printf 'https://claude.test/oauth/authorize?value=only-for-the-browser \n'
    printf 'a-private-fragment'
    exec /bin/sleep 60
    """

    override(:loopyard, :sign_in_command, ["/bin/sh", "-c", line])
    target = {:new, ""}

    log =
      capture_log(fn ->
        :ok = SignIn.start(target)
        eventually(fn -> SignIn.state().phase == :awaiting_code end)
        previous = :sys.get_state(SignIn)
        :ok = SignIn.start(target)
        eventually(fn -> SignIn.state().phase == :awaiting_code end)
        current = :sys.get_state(SignIn)
        assert current.home != previous.home
        refute File.exists?(previous.home)
        assert File.dir?(current.home)
        send(SignIn, {:timeout, previous.timer, :late})
        send(SignIn, {:installed, self(), {:error, "stale"}})
        send(SignIn, {previous.port, {:exit_status, 1}})
        assert SignIn.state().phase == :awaiting_code
        refute inspect(:sys.get_status(SignIn)) =~ "only-for-the-browser"
        send(SignIn, {:timeout, current.timer, :late})
        assert SignIn.state().phase == :failed
        refute File.exists?(current.home)
      end)

    refute log =~ "a-private-fragment"
    refute log =~ "only-for-the-browser"
  end

  @tag :tmp_dir
  test "Claude runs the selected executable in isolation even when its path has spaces", %{
    tmp_dir: dir
  } do
    executable = Path.join(dir, "private Claude client")

    File.write!(executable, """
    #!/bin/sh
    test "$1" = setup-token || exit 2
    test "$HOME" = "$CLAUDE_CONFIG_DIR" || exit 3
    echo 'https://claude.test/oauth/authorize?client=selected'
    exec /bin/sleep 60
    """)

    File.chmod!(executable, 0o700)
    override(:loopyard, :sign_in_command, executable)
    :ok = SignIn.start({:new, ""})
    eventually(fn -> SignIn.state().phase == :awaiting_code end)
    assert SignIn.state().url == "https://claude.test/oauth/authorize?client=selected"
    assert File.stat!(:sys.get_state(SignIn).home).mode |> Bitwise.band(0o777) == 0o700
    SignIn.cancel()
  end

  test "a Codex device code belongs to a single attempt and success clears the private home" do
    root = Path.join(System.tmp_dir!(), "ly-tools-#{Loopyard.new_id()}")
    on_exit(fn -> File.rm_rf!(root) end)
    bin = Path.join([root, "codex-acp", "2.1.0", "node_modules", ".bin"])
    File.mkdir_p!(bin)
    File.write!(Path.join(bin, "codex-acp"), "")
    cli = Path.join(bin, "codex")
    key = "sk-proj-" <> String.duplicate("t", 40)

    File.write!(cli, """
    #!/bin/sh
    test "$1 $2" = "login --device-auth" || exit 1
    test "$HOME" = "$CODEX_HOME" || exit 2
    echo 'https://auth.openai.com/codex/device'
    printf 'XXXX-YYYY'
    read -r _ || exit 3
    echo 'Y'
    read -r _ || exit 4
    echo '{"OPENAI_API_KEY":"#{key}"}' > "$CODEX_HOME/auth.json"
    """)

    File.chmod!(cli, 0o700)
    override(:loopyard_runner, :tools_dir, root)
    assert CodexSignIn.codex() == cli

    {:ok, account} = Accounts.add_codex("", "sk-proj-" <> String.duplicate("u", 40))
    on_exit(fn -> Accounts.remove(account.id) end)
    target = {:account, account.id}
    :ok = CodexSignIn.start(target)
    eventually(fn -> :sys.get_state(CodexSignIn).buffer =~ "XXXX-YYYY" end)
    assert %{phase: :starting, code: nil} = CodexSignIn.state()
    stalled = :sys.get_state(CodexSignIn)
    send(CodexSignIn, {:timeout, stalled.timer, :start})
    assert %{phase: :failed, error: error} = CodexSignIn.state()
    assert error =~ "did not return a code"
    refute File.exists?(stalled.home)

    :ok = CodexSignIn.start(target)
    first = :sys.get_state(CodexSignIn)
    Port.command(first.port, "remaining\n")
    eventually(fn -> CodexSignIn.state().phase == :awaiting end)
    waiting = :sys.get_state(CodexSignIn)
    assert waiting.timer != first.timer
    send(CodexSignIn, {:timeout, first.timer, :start})
    assert CodexSignIn.state().phase == :awaiting
    :ok = CodexSignIn.start(target)
    next = :sys.get_state(CodexSignIn)
    Port.command(next.port, "remaining\n")
    eventually(fn -> CodexSignIn.state().phase == :awaiting end)

    refute File.exists?(first.home)
    assert next.home != first.home
    send(CodexSignIn, {:timeout, waiting.timer, :expired})
    send(CodexSignIn, {first.port, {:exit_status, 0}})
    assert CodexSignIn.state().code == "XXXX-YYYYY"
    refute inspect(:sys.get_status(CodexSignIn)) =~ "XXXX-YYYYY"
    Port.command(next.port, "finish\n")
    eventually(fn -> CodexSignIn.state().phase == :done end)
    assert %{account: id, code: nil, url: nil} = CodexSignIn.state()
    assert id == account.id
    assert {:ok, saved} = Accounts.token(id)
    assert Jason.decode!(saved)["OPENAI_API_KEY"] == key
    refute File.exists?(next.home)
  end

  test "only the installer for this attempt can finish it" do
    installer = SignInCLI.install("claude", fn "claude", nil, _ -> {:ok, "/fixture/claude"} end)
    assert_receive {:installed, ^installer, {:ok, "/fixture/claude"}}, 5_000

    for module <- [SignIn, CodexSignIn] do
      state = %{phase: :installing, installer: installer, target: {:new, ""}}
      assert {:noreply, ^state} = module.handle_info({:installed, self(), {:error, "old"}}, state)
      assert {:noreply, ^state} = module.handle_info({:EXIT, self(), :normal}, state)
    end
  end

  defp override(app, key, value) do
    before = Application.fetch_env(app, key)
    Application.put_env(app, key, value)

    on_exit(fn ->
      case before do
        {:ok, original} -> Application.put_env(app, key, original)
        :error -> Application.delete_env(app, key)
      end
    end)
  end
end
