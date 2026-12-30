defmodule LoopyardWeb.GoogleSignInTest do
  # Signing a Gemini account in with Google: from the page, through Google's
  # CLI (a stand-in for it here), to what an agent is started with.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{GeminiSignIn, Gemini.Credentials}

  @endpoint LoopyardWeb.Endpoint
  @code "4/0AfakeCodeFromGoogle"

  setup do
    before = MapSet.new(Accounts.list(), & &1.id)

    on_exit(fn ->
      GeminiSignIn.cancel()
      Application.delete_env(:loopyard, :gemini_sign_in_command)
      for a <- Accounts.list(), a.id not in before, do: Accounts.remove(a.id)
    end)

    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  # As `agy acp --login` 1.6.5: an address, a line read, then a file in the
  # folder given last, or a refusal.
  defp cli(email \\ "me@example.com") do
    sign_in =
      Jason.encode!(%{
        token: %{access_token: "private-access", refresh_token: "private-refresh"},
        auth_method: "consumer",
        id_token_email: email
      })

    line = ~S"""
    test "$AGY_CLI_FORCE_FILE_TOKEN_STORAGE" = true || exit 9
    test "$HOME/gemini" = "$2" || exit 8
    echo 'Open this link in a browser to log in with Google:'
    echo; echo '  https://accounts.google.com/o/oauth2/auth?state=s1'; echo
    read -r code
    case "$code" in *fakeCode*) ;; *)
      echo "couldn't log in: token exchange failed: oauth2: \"invalid_grant\" \"Bad Request\""; exit 1 ;;
    esac
    mkdir -p "$2/antigravity-cli"
    printf %s "$1" > "$2/antigravity-cli/antigravity-oauth-token"
    """

    Application.put_env(:loopyard, :gemini_sign_in_command, ["/bin/sh", "-c", line, "sh", sign_in])
  end

  defp new, do: Enum.filter(Accounts.list(), &(&1.kind == "gemini"))
  defp paste(page, code), do: page |> form("#google-code", %{code: code}) |> render_submit()

  defp waiting(page) do
    page |> form("#google-start") |> render_submit()
    eventually(fn -> has_element?(page, "#google-open[href^='https://accounts.google.com/']") end)
  end

  test "Google is opened, its code pasted, and the account is there", %{conn: conn} do
    cli()
    {:ok, page, html} = live(conn, ~p"/accounts/new/gemini")
    assert html =~ "Copy the code Google gives you" and html =~ "Paste the code here"
    assert has_element?(page, ~s|#gemini-with-key[href="/accounts/new/gemini/key"]|)
    waiting(page)

    # Copied short: said at once, and the same sign-in goes on.
    assert paste(page, "0Afake") =~ "not the whole code"
    assert has_element?(page, "#google-open")

    paste(page, " #{@code}\n")
    {path, _} = assert_redirect(page, 5_000)
    assert [account] = new()
    assert path in ["/accounts/#{account.id}", "/agents/new"]
    assert account.name == "Gemini" and account.login == "me@example.com"

    {:ok, credential} = Accounts.token(account.id)
    assert Credentials.google?(credential)
    {:ok, _, html} = live(conn, ~p"/accounts/#{account.id}")
    refute html =~ "private-"

    # Nothing asks Google with it: only its CLI may use it.
    assert :ok = Accounts.check(account.id)
    refute Accounts.refused?(Accounts.get(account.id))

    # And again on its own page, as another Google account.
    cli("other@example.com")
    {:ok, page, _} = live(conn, ~p"/accounts/#{account.id}/gemini")
    waiting(page)
    paste(page, "https://antigravity.google/oauth-callback?state=s1&code=4%2F0fakeCode&scope=x")
    assert_redirect(page, "/accounts/#{account.id}", 5_000)
    assert [%{login: "other@example.com"}] = new()
  end

  test "a code Google refuses is said, nothing is kept, and there is a way on", %{conn: conn} do
    cli()
    {:ok, page, _} = live(conn, ~p"/accounts/new/gemini")
    waiting(page)
    paste(page, "4/0AnotherCodeAltogether")
    eventually(fn -> has_element?(page, "#google-failed", "did not accept that code") end)
    assert new() == []
    waiting(page)
  end

  test "the sign-in's folder goes with it, and nothing of it is told or logged" do
    cli()
    GeminiSignIn.subscribe()

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        :ok = GeminiSignIn.start({:new, ""})
        assert_receive {:sign_in, %{phase: :awaiting_code}}, 5_000
        home = :sys.get_state(GeminiSignIn).home
        assert File.dir?(home)
        :ok = GeminiSignIn.code({:new, ""}, @code)
        assert_receive {:sign_in, %{phase: :done} = said}, 5_000
        refute inspect(said) =~ "private-"
        refute File.exists?(home)
      end)

    refute log =~ "private-" or log =~ @code
    assert {:error, _} = GeminiSignIn.code({:new, ""}, @code)
    assert {:error, _} = GeminiSignIn.start({:account, "nobody"})
  end

  test "an agent is started with the sign-in, or with the key, never both" do
    file = %{"token" => %{"refresh_token" => "r"}, "id_token_email" => "a@example.com"}
    google = Jason.encode!(%{google: %{"antigravity-oauth-token" => file}})
    assert {:ok, ^google, "a@example.com"} = Credentials.parse(google)
    assert {:error, _} = Credentials.parse(~s({"google":{"other-file":{}}}))
    assert {:error, _} = Credentials.parse("{not json")

    agent = %Loopyard.Agent{id: "a", folder: "~", account_id: "acct1"}
    facts = %{"home" => "/h", "acp" => %{"command" => "loopyard", "args" => ["acp"]}}
    start = &Loopyard.Gemini.launch(agent, &1, facts, nil, nil, nil)

    spec = start.(google)
    assert "--antigravity-google" in spec.args
    assert spec.env == %{"LOOPYARD_GEMINI_AUTH" => google}
    refute Enum.any?(spec.args, &(&1 =~ "refresh"))

    spec = start.("AQ.key-key-key-key-key-key")
    refute "--antigravity-google" in spec.args
    assert Map.keys(spec.env) == ["GEMINI_API_KEY"]
  end
end
