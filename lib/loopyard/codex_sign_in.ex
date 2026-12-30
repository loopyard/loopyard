defmodule Loopyard.CodexSignIn do
  @moduledoc """
  Signing a Codex account in with ChatGPT from the browser, with no terminal.

  It runs Codex's own device sign-in (`codex login --device-auth`) on this
  machine, in a Codex home made for it alone, and reads the address and the
  one-time code it prints. The owner opens the address on any device,
  enters the code and approves; the command then writes the sign-in to that
  home and ends. The sign-in goes to `Loopyard.Accounts` and nowhere else,
  and the home is removed.

  A home of its own, rather than the owner's `~/.codex`, because a ChatGPT
  sign-in renews itself and an older copy then stops working: the owner's
  own Codex and Loopyard's agents must not share one.

  Codex comes from the codex-acp Loopyard installs (`LoopyardRunner.Tools`),
  else the machine's own; with neither, it is installed first. One sign-in
  at a time; whoever has the page open is told of each step (`subscribe/0`).
  """
  use GenServer

  use Loopyard.StateVersion,
    version: 1,
    keys: [
      :phase,
      :target,
      :url,
      :code,
      :error,
      :account,
      :port,
      :home,
      :buffer,
      :timer,
      :installer
    ]

  alias Loopyard.Accounts
  alias Loopyard.Inference.SignInCLI
  alias LoopyardRunner.Tools

  @topic "codex_sign_in"
  # A stalled CLI should fail promptly. The approval window starts only
  # after the complete device code reaches the page.
  @start_ms 30_000
  @wait_ms 15 * 60_000
  @keep 16_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "Begin: `{:new, name}` adds an account, `{:account, id}` signs one in again."
  def start(target), do: GenServer.call(__MODULE__, {:start, target})

  @doc "Give up, or put a finished one away."
  def cancel, do: GenServer.call(__MODULE__, :cancel)
  def cancel(target), do: GenServer.call(__MODULE__, {:cancel, target})

  @doc "Where it stands: `%{phase:, target:, url:, code:, error:, account:}`. Never the sign-in."
  def state, do: GenServer.call(__MODULE__, :state)

  @idle %{
    phase: :idle,
    target: nil,
    url: nil,
    code: nil,
    error: nil,
    account: nil,
    port: nil,
    home: nil,
    buffer: "",
    timer: nil,
    installer: nil
  }

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    {:ok, @idle}
  end

  @impl true
  def handle_call(:state, _from, state), do: {:reply, public(state), state}

  def handle_call({:cancel, target}, from, %{target: target} = state),
    do: handle_call(:cancel, from, state)

  def handle_call({:cancel, _}, _from, state), do: {:reply, :ok, state}
  def handle_call(:cancel, _from, state), do: {:reply, :ok, tell(stop(state))}

  def handle_call({:start, target}, _from, state) do
    if valid?(target),
      do: start_valid(target, stop(state)),
      else: {:reply, {:error, "No such account."}, state}
  end

  defp start_valid(target, state) do
    case codex() do
      nil ->
        installer = SignInCLI.install("codex")
        timer = :erlang.start_timer(300_000, self(), :install)

        {:reply, :ok,
         tell(%{state | phase: :installing, target: target, installer: installer, timer: timer})}

      codex ->
        {:reply, :ok, begin(%{state | target: target}, codex)}
    end
  end

  @impl true
  def handle_info({:installed, pid, {:ok, _}}, %{installer: pid} = state) when is_pid(pid) do
    Process.cancel_timer(state.timer)
    state = %{state | installer: nil, timer: nil}

    case codex() do
      nil -> {:noreply, failed(state, "Codex was installed but cannot be found.")}
      codex -> {:noreply, begin(state, codex)}
    end
  end

  def handle_info({:installed, pid, {:error, _}}, %{installer: pid} = state) when is_pid(pid),
    do: {:noreply, failed(state, "Codex could not be installed here. Try again.")}

  def handle_info({:EXIT, pid, _}, %{installer: pid} = state) when is_pid(pid),
    do: {:noreply, failed(state, "Codex's installer stopped. Try again.")}

  def handle_info({:timeout, ref, :install}, %{phase: :installing, timer: ref} = state),
    do: {:noreply, failed(state, "Codex took too long to install. Try again.")}

  def handle_info({port, {:data, data}}, %{port: port} = state) when is_port(port) do
    buffer = binary_part_tail(state.buffer <> data)
    text = String.replace(buffer, ~r/\e\[[0-9;]*[A-Za-z]/, "")
    url = Regex.run(~r{https://auth\.openai\.com/\S+}, text)
    # The terminal can split after the fourth character of a longer code.
    # A chunk boundary cannot tell us that the code is complete.
    code = Regex.run(~r/\b([A-Z0-9]{4}-[A-Z0-9]{4,6})(?=\s)/, text, capture: :all_but_first)

    state = %{state | buffer: buffer}

    state =
      if (state.phase == :starting and url) && code do
        Process.cancel_timer(state.timer)
        timer = :erlang.start_timer(@wait_ms, self(), :expired)
        tell(%{state | phase: :awaiting, url: hd(url), code: hd(code), timer: timer})
      else
        state
      end

    {:noreply, state}
  end

  def handle_info({port, {:exit_status, 0}}, %{port: port} = state) when is_port(port) do
    auth = Path.join(state.home, "auth.json")

    result =
      with {:ok, json} <- File.read(auth) do
        case state.target do
          {:new, name} ->
            Accounts.add_codex(name, json)

          {:account, id} ->
            with :error <- Accounts.renew_codex(id, json), do: {:error, "No such account."}
        end
      else
        _ -> {:error, "Codex ended without a sign-in."}
      end

    state = stop(%{state | port: nil})

    case result do
      {:ok, account} ->
        {:noreply, tell(%{state | phase: :done, account: account.id})}

      {:error, text} ->
        {:noreply, tell(%{state | phase: :failed, error: text})}
    end
  end

  def handle_info({port, {:exit_status, _}}, %{port: port} = state) when is_port(port) do
    {:noreply,
     failed(
       %{state | port: nil},
       "The sign-in was not approved in time, or was declined."
     )}
  end

  def handle_info({:timeout, ref, :start}, %{phase: :starting, timer: ref} = state),
    do:
      {:noreply,
       failed(state, "Codex did not return a code. Check the connection and try again.")}

  def handle_info({:timeout, ref, :expired}, %{phase: :awaiting, timer: ref} = state),
    do: {:noreply, failed(state, "The code expired before it was approved.")}

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: stop(state)

  @impl true
  def format_status(status), do: SignInCLI.redact(status)

  defp begin(state, codex) do
    case SignInCLI.open(codex, ["login", "--device-auth"], "CODEX_HOME") do
      {:ok, port, home} ->
        tell(%{
          state
          | phase: :starting,
            port: port,
            home: home,
            timer: :erlang.start_timer(@start_ms, self(), :start)
        })

      :error ->
        failed(state, "Codex sign-in could not be started on this machine.")
    end
  end

  @doc "The codex program to sign in with, or nil."
  def codex do
    # Codex comes inside codex-acp, beside it in node_modules/.bin.
    own =
      with path when is_binary(path) <- Tools.find("codex-acp"),
           codex = Path.join(Path.dirname(path), "codex"),
           true <- File.exists?(codex),
           do: codex,
           else: (_ -> nil)

    Application.get_env(:loopyard, :codex_cmd) || own || Tools.find("codex")
  end

  defp valid?({:new, _}), do: true
  defp valid?({:account, id}), do: match?(%{kind: "codex"}, Accounts.get(id))
  defp valid?(_), do: false

  defp failed(state, text) do
    state = stop(state)
    tell(%{state | phase: :failed, error: text})
  end

  # Ends whatever is under way, keeping only what to say.
  defp stop(state) do
    SignInCLI.stop(state)
    %{@idle | target: state.target}
  end

  defp binary_part_tail(text) when byte_size(text) > @keep,
    do: binary_part(text, byte_size(text) - @keep, @keep)

  defp binary_part_tail(text), do: text

  defp tell(state) do
    Loopyard.broadcast(@topic, {:codex_sign_in, public(state)})
    state
  end

  defp public(state), do: Map.take(state, [:phase, :target, :url, :code, :error, :account])
end
