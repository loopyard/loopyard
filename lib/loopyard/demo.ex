defmodule Loopyard.Demo do
  @moduledoc """
  The public demo's open door: on a server started with

      LOOPYARD_DEMO_LETS_ANYONE_IN=every-visitor-is-an-owner

  anyone who opens a page is let in at once, as a new owner of their own
  ("Visitor 3"), with nothing to allow. It is for the demo on Fly
  (`demo/fly/start.sh`) and nothing else: App Review and anyone else trying
  the app have a server with made-up work and nobody to press Allow.

  It is read here and nowhere else, it is off unless the variable holds
  exactly that sentence, and a server it is on says so in its first lines
  (`Loopyard.Application`). Never set it on a server with real work: every
  visitor would own it.
  """

  alias Loopyard.People

  @var "LOOPYARD_DEMO_LETS_ANYONE_IN"
  @value "every-visitor-is-an-owner"

  @doc "Whether this server lets every visitor in as an owner."
  def open?, do: System.get_env(@var) == @value

  @doc """
  What this server's own machine is started without: on a demo, every way
  to run something of the visitor's own on it, as every visitor owns it.
  The machine's own say, so no switch on its page turns one back on.
  """
  def without, do: if(open?(), do: ["--no-shell", "--no-screen", "--no-awake"], else: [])

  @doc "What a server with the door open says as it starts."
  def warning do
    """
    !!! #{@var} is set: this is a public demo. Anyone who opens it is let
    !!! in as an owner, with nothing to allow. Never run real work here.
    """
  end

  @doc """
  Let a visitor in: a new owner and their first device. Returns the
  device's secret, for the session, or nil when the door is shut.
  """
  def let_in(user_agent, ip) do
    if open?() do
      {:ok, person} = new_visitor(People.list() |> length() |> Kernel.+(1))
      {_device, secret} = People.add_device(person, user_agent, ip)
      secret
    end
  end

  # A name nobody has: Visitor 1, 2, ...; one taken (by a rename) is passed.
  defp new_visitor(n) do
    case People.create("Visitor #{n}", "owner") do
      {:ok, person} -> {:ok, person}
      {:error, _taken} -> new_visitor(n + 1)
    end
  end
end
