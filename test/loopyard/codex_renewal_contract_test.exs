defmodule Loopyard.CodexRenewalContractTest do
  @moduledoc """
  Run with mix test --only codex_cli after a Codex update: the installed
  Codex renews a made-up sign-in with a stand-in for OpenAI's issuer on this
  machine. No account is used.
  """
  use ExUnit.Case, async: false
  alias Loopyard.Codex.{Credentials, Renewal}
  @moduletag :codex_cli
  @moduletag timeout: 60_000

  defp jwt(claims) do
    part = &Base.url_encode64(Jason.encode!(&1), padding: false)
    Enum.join([part.(%{"alg" => "none"}), part.(claims), "c2ln"], ".")
  end

  defp token(lasts) do
    jwt(%{
      "exp" => System.os_time(:second) + lasts,
      "email" => "a@example.com",
      "https://api.openai.com/auth" => %{"chatgpt_account_id" => "acct", "chatgpt_user_id" => "u"}
    })
  end

  # Answers every request with `status` and `body`.
  defp issuer(status, body) do
    {:ok, listen} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listen)

    pid =
      spawn_link(fn ->
        Stream.repeatedly(fn ->
          {:ok, socket} = :gen_tcp.accept(listen)
          {:ok, _} = :gen_tcp.recv(socket, 0, 5_000)
          json = Jason.encode!(body)

          :gen_tcp.send(
            socket,
            "HTTP/1.1 #{status} X\r\ncontent-type: application/json\r\nconnection: close\r\n" <>
              "content-length: #{byte_size(json)}\r\n\r\n" <> json
          )

          :gen_tcp.close(socket)
        end)
        |> Stream.run()
      end)

    :gen_tcp.controlling_process(listen, pid)
    Application.put_env(:loopyard, :codex_renew_url, "http://127.0.0.1:#{port}/oauth/token")
    on_exit(fn -> Application.delete_env(:loopyard, :codex_renew_url) end)
  end

  defp old do
    Jason.encode!(%{
      "auth_mode" => "chatgpt",
      "tokens" => %{
        "id_token" => token(3600),
        "access_token" => token(3600),
        "refresh_token" => "the old one",
        "account_id" => "acct"
      },
      "last_refresh" => "2026-12-01T00:00:00.000000Z"
    })
  end

  setup do
    id = Loopyard.new_id()
    on_exit(fn -> Renewal.done(id) end)
    {:ok, id: id}
  end

  test "renewed, it is read back whole, and again if it was not kept", %{id: id} do
    issuer(200, %{
      "id_token" => token(3600),
      "access_token" => token(864_000),
      "refresh_token" => "the new one"
    })

    old = old()
    assert {:ok, new} = Renewal.renew(id, old)
    assert Credentials.newer?(new, old)
    assert Jason.decode!(new)["tokens"]["refresh_token"] == "the new one"
    assert {:ok, ^new} = Renewal.renew(id, old)
  end

  test "a token used already is refused", %{id: id} do
    issuer(401, %{"error" => %{"code" => "refresh_token_reused", "message" => "used"}})
    assert Renewal.renew(id, old()) == :refused
  end

  test "an issuer that is down is not a refusal", %{id: id} do
    issuer(503, %{})
    assert {:error, _} = Renewal.renew(id, old())
  end
end
