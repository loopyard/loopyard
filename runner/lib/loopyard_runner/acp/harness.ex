defmodule LoopyardRunner.Acp.Harness do
  @moduledoc """
  What an agent behind the bridge can do, composed. ACP is where agents
  start from, not the most they do: each brings its own ways to sign in, be
  steered, ask, plan and work in the background, and a harness is made of
  the parts that fit it.

  `Codex` and `Antigravity` each compose one. `Translate` keeps the session
  and its order, and asks the parts; it never asks which agent it is. A part
  is a module of its own, with the state of the bridge in its hands, so an
  ability only one agent has needs no room made for it in the others:

  - `launch/1`: environment, arguments and tools for the agent's process.
  - `sign_in/1`: the ACP sign-in method it must be told before a session.
  - `opening/1`: what a new session is given, and what is set after it.
  - `options/1`: its settings under the names Loopyard uses.
  - `steering/1`: how a message goes into a turn that is running.
  - `steps/1`: its own tools and events (`LoopyardRunner.Acp.Steps`). A
    harness has as many of these as it needs, asked in order.
  - `questions/1`: its forms.
  - `checkpoints/1`: going on from an earlier turn.
  - `limits/1`, `tokens/1`: what it reports of a plan's use and a turn's.
  - `failures/1`: a turn that failed and only says so in its text.
  - `media/1`: files it takes in a message.

  Two parts that own the same thing are refused when the bridge is compiled.
  """
  alias LoopyardRunner.Acp

  @doc "The composed harness: `name`, and one entry for each part."
  @callback harness() :: map()

  @parts %{
    launch: Acp.Launch,
    sign_in: nil,
    opening: Acp.Opening,
    options: Acp.Options,
    steering: Acp.Steering.None,
    steps: [],
    questions: Acp.Form.Plain,
    checkpoints: Acp.Checkpoint.None,
    limits: Acp.Usage,
    tokens: Acp.Usage,
    failures: Acp.Failures,
    media: Acp.Prompt
  }

  def compose(%{name: name} = base, parts) when is_binary(name) do
    composed =
      Enum.reduce(parts, base, fn part, acc ->
        Map.merge(acc, part, fn
          :steps, a, b -> a ++ b
          key, _, _ -> raise ArgumentError, "#{name} has two parts for #{key}"
        end)
      end)

    case Map.keys(composed) -- [:name | Map.keys(@parts)] do
      [] -> Map.merge(@parts, composed)
      keys -> raise ArgumentError, "#{name} has parts nothing asks for: #{inspect(keys)}"
    end
  end

  for part <-
        [:launch, :sign_in, :opening, :options, :steering, :questions] ++
          [:checkpoints, :limits, :tokens, :failures, :media] do
    def unquote(part)(value), do: %{unquote(part) => value}
  end

  def steps(modules), do: %{steps: List.wrap(modules)}

  @doc "The harness for the flags the bridge was started with."
  def for(%{antigravity_account: account} = opts) when is_binary(account),
    do:
      if(opts[:antigravity_google], do: Acp.Antigravity.google(), else: Acp.Antigravity.harness())

  # A bridge started with no account runs codex-acp, as it always has.
  def for(_opts), do: Acp.Codex.harness()

  @doc "The first answer one of the harness's steps gives, or `:pass`."
  def first(t, fun, args) do
    Enum.find_value(t.harness.steps, :pass, fn step ->
      case apply(step, fun, args) do
        :pass -> nil
        answer -> answer
      end
    end)
  end
end
