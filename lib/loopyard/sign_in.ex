defmodule Loopyard.SignIn do
  @moduledoc """
  Signing an account in to Claude from the browser, with no terminal.

  It runs Claude Code's own `claude setup-token` on this machine under a
  pseudo-terminal, reads the sign-in address it prints, and waits. The owner
  opens that address on any device, signs in with Claude, and pastes the code
  Claude shows back here; this types it into the command, which prints the
  long-lived token. The token goes straight to `Loopyard.Accounts` and nowhere
  else: it is never broadcast, logged or put in a page, and what this process
  holds of the command's output is left out of crash reports.

  One sign-in at a time. Whoever has the Accounts page open is told of each
  step (`subscribe/0`), so the page can be left for the sign-in and come back to.
  """
  use GenServer

  use Loopyard.StateVersion,
    version: 1,
    keys: [:phase, :target, :account, :url, :error, :port, :home, :installer, :buffer, :timer]

  require Logger

  alias Loopyard.Accounts
  alias Loopyard.Inference.SignInCLI
  alias LoopyardRunner.Tools

  @topic "sign_in"
  @prefix "sk-ant-oat01-"
  # How long the owner has to come back with the code, and Claude to answer it.
  @code_ms 10 * 60_000
  @exchange_ms 25_000
  @start_ms 30_000
  @keep 64_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def subscribe, do: Loopyard.subscribe(@topic)

  @doc """
  Begin. `{:new, name}` adds an account under that name (`""` leaves the
  naming to `Loopyard.Accounts.add/2`); `{:account, id}`
  gives an account that is already here a new token.
  """
  def start(target), do: GenServer.call(__MODULE__, {:start, target})

  @doc "The code Claude showed after signing in."
  def code(target, code), do: GenServer.call(__MODULE__, {:code, target, code})
  def code(code), do: GenServer.call(__MODULE__, {:code, code})

  @doc "Give up, or put a finished one away."
  def cancel, do: GenServer.call(__MODULE__, :cancel)
  def cancel(target), do: GenServer.call(__MODULE__, {:cancel, target})

  @doc "Where it stands: `%{phase:, target:, url:, error:}`. Never the token."
  def state, do: GenServer.call(__MODULE__, :state)

  # --- server ---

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

  @impl true
  def init(_opts) do
    Process.flag(:trap_exit, true)
    {:ok, @idle}
  end

  @impl true
  def handle_call(:state, _from, state), do: {:reply, public(state), state}

  def handle_call({:start, target}, _from, state) do
    case valid(target) do
      :ok -> begin_sign_in(target, state)
      {:error, _} = error -> {:reply, error, state}
    end
  end

  def handle_call({:code, target, code}, from, %{target: target} = state),
    do: handle_call({:code, code}, from, state)

  def handle_call({:code, _, _}, _from, state),
    do: {:reply, {:error, "This sign-in has changed. Start again."}, state}

  def handle_call({:code, code}, _from, %{phase: :awaiting_code} = state) do
    code = String.trim(code)

    # What Claude gave may be the token itself: kept, nothing to exchange.
    if String.starts_with?(code, "sk-ant-") and code =~ ~r/\A[A-Za-z0-9_-]{40,}\z/,
      do: {:reply, :ok, store(state, code)},
      else: exchange(code, state)
  end

  def handle_call({:code, _code}, _from, state),
    do: {:reply, {:error, "There is no sign-in waiting for a code."}, state}

  def handle_call({:cancel, target}, from, %{target: target} = state),
    do: handle_call(:cancel, from, state)

  def handle_call({:cancel, _}, _from, state), do: {:reply, :ok, state}
  def handle_call(:cancel, _from, state), do: {:reply, :ok, tell(stop(state))}

  defp begin_sign_in(target, state) do
    stop(state)

    case Application.get_env(:loopyard, :sign_in_command) || Tools.find("claude") do
      nil ->
        state = %{
          @idle
          | phase: :installing,
            target: target,
            installer: SignInCLI.install("claude")
        }

        {:reply, :ok, state |> timer(300_000) |> tell()}

      command ->
        state = start_command(target, command)
        reply = if state.phase == :failed, do: {:error, state.error}, else: :ok
        {:reply, reply, state}
    end
  end

  defp exchange(code, state) do
    with [_, port, rest] <-
           Regex.run(
             ~r"\Ahttps?://(?:localhost|127\.0\.0\.1):(\d{2,5})(/callback\?[\x21-\x7E]+)\z",
             code
           ),
         :ok <- replay(String.to_integer(port), rest) do
      {:reply, :ok,
       %{state | phase: :exchanging, buffer: "", error: nil} |> timer(@exchange_ms) |> tell()}
    else
      {:error, text} -> {:reply, {:error, text}, state}
      _ -> typed(code, state)
    end
  end

  # Signing in on another device can end on an address of that device's own
  # (`localhost:PORT/callback?…`) that nothing there answers: the one waiting
  # for it is Claude's sign-in on this machine. Pasted here, the same request
  # is made on this machine, to that port and that path only.
  defp replay(port, rest) do
    with {:ok, socket} <- :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false], 3_000),
         :ok <-
           :gen_tcp.send(
             socket,
             "GET #{rest} HTTP/1.1\r\nHost: localhost:#{port}\r\nConnection: close\r\n\r\n"
           ) do
      :gen_tcp.recv(socket, 0, 5_000)
      :gen_tcp.close(socket)
      :ok
    else
      _ ->
        {:error, "Nothing on this machine is waiting at that address. Start the sign-in again."}
    end
  end

  defp typed(code, state) do
    if code != "" and byte_size(code) <= 2048 and code =~ ~r/\A[\x21-\x7E]+\z/ do
      # The command is a full-screen program reading keys. A long code
      # arrives as a paste, and an Enter inside the paste is part of it: Enter
      # (a carriage return) is pressed apart, a moment later.
      Port.command(state.port, code)
      state = timer(%{state | phase: :exchanging, buffer: "", error: nil}, @exchange_ms)
      Process.send_after(self(), {:enter, state.timer}, 700)
      {:reply, :ok, tell(state)}
    else
      {:reply, {:error, "That does not look like the code Claude shows."}, state}
    end
  end

  @impl true
  def handle_info({:installed, pid, {:ok, path}}, %{installer: pid} = state) when is_pid(pid) do
    Process.cancel_timer(state.timer)
    {:noreply, start_command(state.target, path)}
  end

  def handle_info({:installed, pid, {:error, _}}, %{installer: pid} = state) when is_pid(pid),
    do: {:noreply, fail(state, "Claude Code could not be installed here. Try again.")}

  def handle_info({:EXIT, pid, _}, %{installer: pid} = state) when is_pid(pid),
    do: {:noreply, fail(state, "Claude Code's installer stopped. Try again.")}

  def handle_info({port, {:data, data}}, %{port: port} = state) when is_port(port) do
    buffer = state.buffer <> data
    buffer = binary_part(buffer, max(byte_size(buffer) - @keep, 0), min(byte_size(buffer), @keep))
    {:noreply, read(%{state | buffer: buffer})}
  end

  def handle_info({port, {:exit_status, _status}}, %{port: port} = state) when is_port(port) do
    {:noreply,
     fail(%{state | port: nil}, "Claude's sign-in stopped before it finished. Start it again.")}
  end

  def handle_info({:timeout, ref, :late}, %{phase: :installing, timer: ref} = state),
    do: {:noreply, fail(state, "Claude Code took too long to install. Try again.")}

  def handle_info({:timeout, ref, :late}, %{phase: :starting, timer: ref} = state),
    do:
      {:noreply,
       fail(state, "Claude Code did not show a sign-in address. Is it installed on this machine?")}

  def handle_info({:timeout, ref, :late}, %{phase: :awaiting_code, timer: ref} = state),
    do: {:noreply, fail(state, "The sign-in waited ten minutes for its code and was put away.")}

  def handle_info({:timeout, ref, :late}, %{phase: :exchanging, timer: ref} = state),
    do:
      {:noreply,
       fail(
         state,
         "Claude did not accept that code. It may be from an earlier try. Sign in again for a new one."
       )}

  def handle_info({:enter, ref}, %{phase: :exchanging, port: port, timer: ref} = state)
      when is_port(port) do
    Port.command(port, "\r")
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: stop(state)

  # The command's output may hold the token.
  @impl true
  def format_status(status), do: SignInCLI.redact(status)

  # --- reading what the command prints ---

  defp read(state) do
    text = clean(state.buffer)

    cond do
      token = match(~r/(#{Regex.escape(@prefix)}[A-Za-z0-9_-]{20,})[^A-Za-z0-9_-]/, text) ->
        store(state, token)

      state.phase == :exchanging and
          text =~ ~r/OAuth\s*error|Invalid\s*code|Press\s*Enter\s*to\s*retry/i ->
        fail(state, "Claude did not accept that code. Start again and paste the whole of it.")

      # A code copied short is turned away at once, and Claude goes on
      # waiting for the whole of it: so does the page, with the reason.
      state.phase == :exchanging and text =~ ~r/full\s*code|Copy\s*all\s*of\s*it/i ->
        %{
          state
          | phase: :awaiting_code,
            buffer: "",
            error:
              "That is not the whole code. Copy all of it from Claude's page, including the # in the middle, and paste it again."
        }
        |> timer(@code_ms)
        |> tell()

      state.phase == :starting ->
        # The space after it shows the whole address has arrived.
        case match(~r{(https://[^\s]*oauth[^\s]*)\s}, text) do
          nil -> state
          url -> %{state | phase: :awaiting_code, url: url} |> timer(@code_ms) |> tell()
        end

      true ->
        state
    end
  end

  defp match(regex, text) do
    case Regex.run(regex, text) do
      [_, found] -> found
      _ -> nil
    end
  end

  # A terminal's colour, cursor and title codes mean nothing here.
  defp clean(raw) do
    raw
    |> String.replace(~r/\e\[[0-9;?]*[ -\/]*[@-~]/, " ")
    |> String.replace(~r/\e\][^\a\e]*(?:\a|\e\\)/, "")
    |> String.replace(~r/\e[()][A-Za-z0-9]|\e[=>]/, "")
    |> String.replace("\r", "\n")
    |> String.replace(~r/[^\x20-\x7E\n]/, "")
  end

  defp store(state, token) do
    result =
      case state.target do
        {:new, name} -> Accounts.add(name, token)
        {:account, id} -> Accounts.renew(id, token)
      end

    state = stop(state, false)

    case result do
      {:ok, account} ->
        # Proved at once: the token is tried and what the account has left read.
        Accounts.check_soon(account.id, true)
        tell(%{state | phase: :done, account: account.id})

      _ ->
        tell(%{state | phase: :failed, error: "Signed in, but the token could not be saved."})
    end
  end

  defp fail(state, text) do
    Logger.warning("Claude sign-in failed in #{state.phase}")
    tell(%{stop(state, false) | phase: :failed, error: text})
  end

  # --- the command ---

  defp valid({:new, name}) when is_binary(name) do
    cond do
      String.trim(name) != "" and Enum.any?(Accounts.list(), &(&1.name == String.trim(name))) ->
        {:error, "There is already an account called that."}

      true ->
        :ok
    end
  end

  defp valid({:account, id}) do
    with %{} = account <- Accounts.get(id),
         __MODULE__ <- Loopyard.Inference.Providers.inline_sign_in(account) do
      :ok
    else
      _ -> {:error, "No such account."}
    end
  end

  defp valid(_), do: {:error, "Nothing to sign in."}

  # Wide, so the address and the token are each on one line. BROWSER is a
  # program that does nothing: the owner may be on another device, and a
  # browser opening on this machine would help nobody.
  defp start_command(target, command) do
    state = %{@idle | target: target}

    {exe, args, env} =
      case command do
        [exe | args] ->
          {exe, args, %{}}

        path ->
          {exe, args} =
            command(~S(stty cols 2000 rows 50; exec "$LOOPYARD_SIGN_IN_CLI" setup-token))

          {exe, args, %{"LOOPYARD_SIGN_IN_CLI" => path, "DISABLE_AUTOUPDATER" => "1"}}
      end

    with true <- is_binary(exe) and File.exists?(exe),
         {:ok, port, home} <- SignInCLI.open(exe, args, "CLAUDE_CONFIG_DIR", env) do
      %{state | phase: :starting, port: port, home: home} |> timer(@start_ms) |> tell()
    else
      false -> fail(state, "This machine has no `script` program to run Claude's sign-in with.")
      :error -> fail(state, "Claude's sign-in could not be started on this machine.")
    end
  end

  # `script` gives the command a terminal; its arguments differ by system.
  defp command(line) do
    exe = System.find_executable("script")

    case :os.type() do
      {:unix, :darwin} -> {exe, ["-q", "/dev/null", "/bin/sh", "-c", line]}
      _ -> {exe, ["-qfc", line, "/dev/null"]}
    end
  end

  defp stop(state, reset \\ true) do
    SignInCLI.stop(state)
    if reset, do: @idle, else: %{@idle | target: state.target}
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
