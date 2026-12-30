defmodule Loopyard.GeminiSignIn do
  @moduledoc """
  Signing a Gemini account in with Google from the browser: no terminal, no
  API key and nothing to set up in Google Cloud.

  It runs the Antigravity CLI's own sign-in (`agy acp --login`) on this
  machine, in a folder made for it alone, and reads the address it prints.
  The owner opens that on any device, chooses a Google account, and pastes
  back the code (or the address of the page they landed on). The command
  writes the sign-in to its folder and ends. It goes to `Loopyard.Accounts`
  and nowhere else, and the folder is removed.

  The CLI keeps a sign-in in the Mac's keychain, one for the whole machine.
  `AGY_CLI_FORCE_FILE_TOKEN_STORAGE` has it use a file instead, so the
  owner's own `agy` is left alone and accounts do not replace each other.

  One at a time; whoever has the page open is told of each step
  (`subscribe/0`). Never logged, broadcast or put in a page.
  """
  use GenServer

  use Loopyard.StateVersion,
    version: 1,
    keys: [:phase, :target, :account, :url, :error, :port, :home, :installer, :buffer, :timer]

  alias Loopyard.{Accounts, Gemini.Credentials, Inference.SignInCLI}
  alias LoopyardRunner.Tools

  @topic "gemini_sign_in"
  @install_ms 300_000
  @start_ms 30_000
  @code_ms 10 * 60_000
  @exchange_ms 40_000
  @keep 16_000

  @idle %{
    phase: :idle,
    target: nil,
    account: nil,
    url: nil,
    error: nil,
    port: nil,
    home: nil,
    installer: nil,
    buffer: "",
    timer: nil
  }

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "Begin: `{:new, name}` adds an account, `{:account, id}` signs one in again."
  def start(target), do: GenServer.call(__MODULE__, {:start, target})

  @doc "The code Google's page showed, or the address of that page."
  def code(target, code), do: GenServer.call(__MODULE__, {:code, target, code})

  @doc "Give up, or put a finished one away."
  def cancel, do: GenServer.call(__MODULE__, :cancel)
  def cancel(target), do: GenServer.call(__MODULE__, {:cancel, target})

  @doc "Where it stands: `%{phase:, target:, account:, url:, error:}`. Never the sign-in."
  def state, do: GenServer.call(__MODULE__, :state)

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    {:ok, @idle}
  end

  @impl true
  def handle_call(:state, _from, state), do: {:reply, public(state), state}

  def handle_call({:start, target}, _from, state) do
    if valid?(target) do
      state = %{stop(state) | target: target}

      case program() do
        nil ->
          state = %{state | phase: :installing, installer: SignInCLI.install("gemini")}
          {:reply, :ok, state |> timer(@install_ms) |> tell()}

        program ->
          {:reply, :ok, begin(state, program)}
      end
    else
      {:reply, {:error, "No such account."}, state}
    end
  end

  def handle_call({:code, target, text}, _from, %{target: target, phase: :awaiting_code} = state) do
    text = String.trim(text)

    if code?(text) do
      Port.command(state.port, text <> "\n")
      state = %{state | phase: :exchanging, error: nil, buffer: ""}
      {:reply, :ok, state |> timer(@exchange_ms) |> tell()}
    else
      {:reply,
       {:error, "That is not the whole code. Copy it again from Google's page, then paste it."},
       state}
    end
  end

  def handle_call({:code, _, _}, _from, state),
    do: {:reply, {:error, "There is no sign-in waiting for a code. Start it again."}, state}

  def handle_call({:cancel, target}, _from, %{target: target} = state),
    do: {:reply, :ok, tell(%{stop(state) | target: nil})}

  def handle_call({:cancel, _}, _from, state), do: {:reply, :ok, state}
  def handle_call(:cancel, _from, state), do: {:reply, :ok, tell(%{stop(state) | target: nil})}

  @impl true
  def handle_info({:installed, pid, result}, %{installer: pid} = state) when is_pid(pid) do
    state = %{state | installer: nil}

    case {result, program()} do
      {{:ok, _}, program} when program != nil -> {:noreply, begin(state, program)}
      _ -> {:noreply, fail(state, "Google's CLI could not be installed here. Try again.")}
    end
  end

  def handle_info({:EXIT, pid, _}, %{installer: pid} = state) when is_pid(pid),
    do: {:noreply, fail(state, "The installer of Google's CLI stopped. Try again.")}

  def handle_info({port, {:data, data}}, %{port: port} = state) when is_port(port) do
    buffer = state.buffer <> data
    size = min(byte_size(buffer), @keep)
    state = %{state | buffer: binary_part(buffer, byte_size(buffer), -size)}

    # The space after it shows that the whole address has come.
    case state.phase == :starting &&
           Regex.run(~r{(https://accounts\.google\.com/\S+)\s}, state.buffer) do
      [_, url] ->
        {:noreply, %{state | phase: :awaiting_code, url: url} |> timer(@code_ms) |> tell()}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({port, {:exit_status, 0}}, %{port: port, phase: :exchanging} = state)
      when is_port(port) do
    kept =
      with {:ok, credential} <- Credentials.collect(gemini_dir(state.home)),
           do: keep(state.target, credential)

    state = stop(%{state | port: nil})

    case kept do
      {:ok, account} -> {:noreply, tell(%{state | phase: :done, account: account.id})}
      _ -> {:noreply, fail(state, "Google signed you in, but its CLI did not keep the sign-in.")}
    end
  end

  def handle_info({port, {:exit_status, _}}, %{port: port} = state) when is_port(port),
    do: {:noreply, fail(%{state | port: nil}, ended(state))}

  def handle_info({:timeout, ref, :late}, %{timer: ref, phase: phase} = state) do
    text =
      case phase do
        :installing ->
          "Google's CLI took too long to install. Try again."

        :starting ->
          "Google's CLI did not give a sign-in address. Check the connection, then try again."

        :awaiting_code ->
          "The sign-in waited ten minutes for its code. Start it again."

        _ ->
          "Google took too long to answer. Try again."
      end

    {:noreply, fail(state, text)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: stop(state)

  @impl true
  def format_status(status), do: SignInCLI.redact(status)

  defp ended(%{phase: :exchanging, buffer: said}) do
    if said =~ ~r/invalid_grant|state/i,
      do:
        "Google did not accept that code. It may be from an earlier try: sign in again for a new one.",
      else: "Google did not finish the sign-in. Try again."
  end

  defp ended(_), do: "The sign-in stopped before it finished. Try again."

  defp keep({:new, name}, credential), do: Accounts.connect("gemini", name, credential)

  defp keep({:account, id}, credential) do
    with {:ok, _} = kept <- Accounts.reconnect("gemini", id, credential) do
      {:ok, _, login} = Credentials.parse(credential)
      if login, do: Accounts.note(id, login), else: kept
    end
  end

  # What Google gives is one word, with a slash near its start; or the
  # address of the page it is on, which carries it.
  defp code?(text) do
    byte_size(text) <= 4096 and
      (text =~ ~r"\A\d/[A-Za-z0-9_-]{10,}\z" or
         text =~ ~r"\Ahttps?://[\x21-\x7E]+[?&]code=[\x21-\x7E]{10,}\z")
  end

  defp program do
    case Application.get_env(:loopyard, :gemini_sign_in_command) || Tools.find("agy") do
      nil -> nil
      [_ | _] = command -> command
      path -> [path, "acp", "--disable-telemetry", "--login", "--gemini-dir"]
    end
  end

  # The folder's name is known only once it is made, so a shell says it.
  defp begin(state, program) do
    line = ~S(exec "$@" "$HOME/gemini")

    vars = %{
      "AGY_CLI_FORCE_FILE_TOKEN_STORAGE" => "true",
      "AGY_CLI_DISABLE_AUTO_UPDATE" => "1"
    }

    case SignInCLI.open("/bin/sh", ["-c", line, "sh" | program], "LOOPYARD_SIGN_IN", vars) do
      {:ok, port, home} ->
        %{state | phase: :starting, port: port, home: home, buffer: ""}
        |> timer(@start_ms)
        |> tell()

      :error ->
        fail(state, "Google's sign-in could not be started on this machine.")
    end
  end

  defp gemini_dir(home), do: Path.join(home, "gemini")

  defp valid?({:new, name}), do: is_binary(name)
  defp valid?({:account, id}), do: match?(%{kind: "gemini"}, Accounts.get(id))
  defp valid?(_), do: false

  defp fail(state, text), do: tell(%{stop(state) | phase: :failed, error: text})

  # Ends whatever is under way, keeping only whose it was.
  defp stop(state) do
    SignInCLI.stop(state)
    %{@idle | target: state.target}
  end

  defp timer(state, ms) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: :erlang.start_timer(ms, self(), :late)}
  end

  defp tell(state) do
    Loopyard.broadcast(@topic, {:sign_in, public(state)})
    state
  end

  defp public(state), do: Map.take(state, [:phase, :target, :account, :url, :error])
end
