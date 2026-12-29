defmodule Loopyard.DemoTest do
  # The demo's open door makes every visitor an owner, so its machine must
  # give none of them a shell or its screen.
  use ExUnit.Case, async: false
  alias Loopyard.Demo

  @var "LOOPYARD_DEMO_LETS_ANYONE_IN"

  test "a demo's machine refuses a shell and its screen; any other server's does not" do
    on_exit(fn -> System.delete_env(@var) end)
    assert Demo.without() == []

    System.put_env(@var, "every-visitor-is-an-owner")

    {opts, [], []} =
      OptionParser.parse(Demo.without(),
        switches: [shell: :boolean, screen: :boolean, awake: :boolean]
      )

    assert Enum.sort(LoopyardRunner.CLI.refused(opts)) == ["awake", "screen", "shell"]
  end
end
