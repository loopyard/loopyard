defmodule LoopyardWeb.SigninReview6Test do
  @moduledoc """
  From a sixth review: the socket-file port lock giving way once its
  never-accepted queue fills, and a request made by one person's link
  listed on another person's Add a device.
  """
  use ExUnit.Case, async: false

  alias Loopyard.{Pairing, PortLock}

  defp page, do: spawn(fn -> Process.sleep(:infinity) end)

  test "a port held by socket file (--bind ::) stays held however often it is checked" do
    port = 47_000 + :rand.uniform(1_000)
    any6 = {0, 0, 0, 0, 0, 0, 0, 0}
    :ok = PortLock.hold(port, any6)

    try do
      # Every check (and every second server starting) connects and leaves;
      # the holder never accepts, so each connection stays queued.
      answers = for _ <- 1..20, do: PortLock.held?(port, any6)

      assert Enum.all?(answers),
             "the lock was taken over after #{Enum.find_index(answers, &(!&1))} checks: #{inspect(answers)}"
    after
      PortLock.release(port)
      File.rm(Path.join(System.tmp_dir!(), "loopyard-port-#{port}.sock"))
    end
  end

  test "an app request made by one person's link is not listed on another person's Add a device" do
    pid = page()
    info = %{name: "iPhone", kind: "phone", ip: "192.168.1.77", via: :app, for: "person-a"}
    {:ok, digits} = Pairing.request(pid, info, nil, "page-x")

    try do
      refute Enum.any?(Pairing.from_app("person-b"), fn {d, _, _} -> d == digits end),
             "person B's page lists (and on Allow elsewhere, refuses) a request made by person A's link"
    after
      Pairing.refuse(digits)
    end
  end
end
