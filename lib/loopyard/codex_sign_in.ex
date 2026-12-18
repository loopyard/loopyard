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
  require Logger

  alias Loopyard.Accounts
  alias LoopyardRunner.Tools

  @topic "codex_sign_in"
  # The code works for fifteen minutes.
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
    os_pid: nil,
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
    cond do
      codex = codex() ->
        {:reply, :ok, begin(%{state | target: target}, codex)}

      true ->
        # No Codex here yet: installed first, then begun.
        me = self()

        {:ok, pid} =
          Task.start_link(fn ->
            send(me, {:installed, Tools.ensure("codex", nil, fn _ -> :ok end)})
          end)

        {:reply, :ok, tell(%{state | phase: :installing, target: target, installer: pid})}
    end
  end

  @impl true
  def handle_info({:installed, {:ok, _}}, %{phase: :installing} = state) do
    case codex() do
      nil -> {:noreply, failed(state, "Codex was installed but cannot be found.")}
      codex -> {:noreply, begin(state, codex)}
    end
  end

  def handle_info({:installed, {:error, text}}, %{phase: :installing} = state),
    do: {:noreply, failed(state, "Codex could not be installed here: " <> text)}

  def handle_info({port, {:data, data}}, %{port: port} = state) do
    buffer = binary_part_tail(state.buffer <> data)
    text = String.replace(buffer, ~r/\e\[[0-9;]*[A-Za-z]/, "")
    url = Regex.run(~r{https://auth\.openai\.com/\S+}, text)
    code = Regex.run(~r/\b([A-Z0-9]{4}-[A-Z0-9]{4,6})\b/, text, capture: :all_but_first)

    state = %{state | buffer: buffer}

    state =
      if (state.phase == :starting and url) && code,
        do: tell(%{state | phase: :awaiting, url: hd(url), code: hd(code)}),
        else: state

    {:noreply, state}
  end

  def handle_info({port, {:exit_status, 0}}, %{port: port} = state) do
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

    state = %{state | port: nil, os_pid: nil}

    case result do
      {:ok, account} ->
        clean(state)

        {:noreply,
         tell(%{
           state
           | phase: :done,
             account: account.id,
             home: nil,
             timer: cancel_timer(state.timer)
         })}

      {:error, text} ->
        {:noreply, failed(state, text)}
    end
  end

  def handle_info({port, {:exit_status, _}}, %{port: port} = state) do
    text = state.buffer |> String.replace(~r/\e\[[0-9;]*[A-Za-z]/, "") |> String.trim()
    Logger.info("codex sign-in ended without a sign-in: #{String.slice(text, -400, 400)}")

    {:noreply,
     failed(
       %{state | port: nil, os_pid: nil},
       "The sign-in was not approved in time, or was declined."
     )}
  end

  def handle_info(:expired, state),
    do: {:noreply, failed(state, "The code expired before it was approved.")}

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: stop(state)

  defp begin(state, codex) do
    home = Path.join(System.tmp_dir!(), "loopyard-codex-sign-in-#{Loopyard.new_id()}")
    File.mkdir_p!(home)
    File.chmod!(home, 0o700)

    port =
      Port.open({:spawn_executable, codex}, [
        :binary,
        :exit_status,
        :stderr_to_stdout,
        args: ["login", "--device-auth"],
        env: [
          {~c"CODEX_HOME", String.to_charlist(home)},
          {~c"PATH", String.to_charlist(LoopyardRunner.OS.path())},
          # Nothing is opened on this machine: the owner may be elsewhere.
          {~c"BROWSER", String.to_charlist(System.find_executable("true") || "/usr/bin/true")}
        ]
      ])

    os_pid = port |> Port.info(:os_pid) |> elem(1)

    tell(%{
      state
      | phase: :starting,
        port: port,
        os_pid: os_pid,
        home: home,
        buffer: "",
        error: nil,
        timer: Process.send_after(self(), :expired, @wait_ms)
    })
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

    own || Tools.find("codex")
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
    if state.os_pid,
      do: System.cmd("kill", ["-TERM", to_string(state.os_pid)], stderr_to_stdout: true)

    if state.port && Port.info(state.port), do: Port.close(state.port)
    if state.installer, do: Process.exit(state.installer, :kill)
    clean(state)
    cancel_timer(state.timer)
    %{@idle | target: state.target}
  end

  defp clean(%{home: home}) when is_binary(home), do: File.rm_rf(home)
  defp clean(_), do: :ok

  defp cancel_timer(nil), do: nil
  defp cancel_timer(ref), do: Process.cancel_timer(ref) && nil

  defp binary_part_tail(text) when byte_size(text) > @keep,
    do: binary_part(text, byte_size(text) - @keep, @keep)

  defp binary_part_tail(text), do: text

  defp tell(state) do
    Loopyard.broadcast(@topic, {:codex_sign_in, public(state)})
    state
  end

  defp public(state), do: Map.take(state, [:phase, :target, :url, :code, :error, :account])
end
