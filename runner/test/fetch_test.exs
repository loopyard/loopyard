defmodule LoopyardRunner.FetchTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.Fetch

  # Something listening in the clear, which says whether anyone came.
  defp listening do
    test = self()
    {:ok, listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])

    spawn_link(fn ->
      with {:ok, socket} <- :gen_tcp.accept(listen) do
        send(test, {:came, :gen_tcp.recv(socket, 0, 2_000)})
      end
    end)

    {:ok, port} = :inet.port(listen)
    "http://127.0.0.1:#{port}"
  end

  test "held to a key, plain http is refused before anything is sent" do
    pin = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))
    url = listening()

    assert {:error, text} = Fetch.request(url, pin, "POST", "/machines/join/code", "name=x")
    assert text =~ "https"
    refute_receive {:came, _}, 300

    assert {:error, _} =
             Fetch.download(url, pin, "/download/x", Path.join(System.tmp_dir!(), "x"))

    refute_receive {:came, _}, 300
  end

  test "a join over plain http sends nothing: not its code, its name or its certificate" do
    pin = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))
    url = listening()

    assert {:error, text} =
             LoopyardRunner.Join.ask(url, pin, String.duplicate("c", 43), "studio", "cert")

    assert text =~ "https"
    refute_receive {:came, _}, 300

    assert {:error, text} =
             LoopyardRunner.Join.answer(url, pin, String.duplicate("c", 43), pin)

    assert text =~ "https"
    refute_receive {:came, _}, 300
  end

  test "without a key, plain http is for loopback, and is sent" do
    url = listening()
    assert {:error, _} = Fetch.request(url, nil, "GET", "/nothing")
    assert_receive {:came, {:ok, "GET /nothing" <> _}}, 2_000
  end
end
