defmodule Loopyard.Pairing do
  @moduledoc """
  Letting in a device that has no link: it shows a short code, and someone
  already signed in types that code on their own device and allows it.

  The new device's sign-in page asks for a code (`request/2`) and waits.
  Six digits is enough because the code is not a secret that lets anyone in:
  it only names which waiting device is meant. What lets it in is a person
  who is signed in typing it and pressing Allow, after being shown what kind
  of device is asking and from where. Someone else's device showing a code
  gets nothing unless a person here types that very code.

  The digits do not change while they wait. Changing them every half
  minute, as a code that is a secret does, would guard nothing here (there
  is nothing to guess: a guessed code lets nobody in, and only someone
  signed in can allow one) and would move the digits while two screens are
  being compared. What limits a request is that it is short-lived.

  Nothing is kept on disk. A request ends when its page closes, when it is
  allowed, or after five minutes; at most fifty wait at once, so a stranger
  opening sign-in pages cannot fill memory.
  """
  use GenServer

  alias Loopyard.{Links, Person}

  @ttl_ms 5 * 60_000
  @most 50
  # Of those, how many may be asking through the relay.
  @most_relayed 20
  # How often codes that ran out are cleared, and their devices told.
  @sweep_ms 30_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Ask to be let in. `info` is what to show the person who allows it
  (`%{name:, kind:, ip:}`). The calling process is told `{:paired, code}`
  with a one-time link's code when allowed. `{:ok, digits}` or `:busy`.
  """
  def request(pid, info) do
    answer = GenServer.call(__MODULE__, {:request, pid, info})

    Loopyard.SignInLog.note(
      if(answer == :busy, do: "code-busy", else: "code-asked"),
      name: info[:name],
      from: info[:ip],
      via: info[:via]
    )

    answer
  end

  @doc "The device waiting under `digits`, or nil."
  def waiting(digits), do: GenServer.call(__MODULE__, {:waiting, clean(digits)})

  @doc """
  The devices waiting that came by the Loopyard app (`info.via == :app`),
  oldest first, as `{digits, info, pid}`: a page opened after they asked
  shows them all the same.
  """
  def from_app, do: GenServer.call(__MODULE__, :from_app)

  @doc "Let the device waiting under `digits` in as `person`. `:ok` or `:error`."
  def allow(digits, %Person{} = person) do
    answer = GenServer.call(__MODULE__, {:allow, clean(digits), person})
    Loopyard.SignInLog.note("code-allowed", by: person.id, answer: answer)
    answer
  end

  @doc """
  Turn the device waiting under `digits` away. It is told `:refused`, and
  its code stops meaning anything.
  """
  def refuse(digits) do
    answer = GenServer.call(__MODULE__, {:refuse, clean(digits)})
    Loopyard.SignInLog.note("code-refused", answer: answer)
    answer
  end

  defp clean(digits), do: digits |> to_string() |> String.replace(~r/\D/, "")

  @impl true
  def init(nil) do
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{}}
  end

  @impl true
  def handle_call({:request, pid, info}, _from, state) do
    state = expire(state)

    # Anyone on the internet can ask through the relay, so those asking
    # that way share part of the places: they cannot take them all from a
    # device at home.
    relayed = Enum.count(state, fn {_digits, entry} -> entry.info[:ip] == "relay" end)

    if map_size(state) >= @most or (info[:ip] == "relay" and relayed >= @most_relayed) do
      {:reply, :busy, state}
    else
      digits = fresh(state)
      ref = Process.monitor(pid)
      entry = %{pid: pid, ref: ref, info: info, until: Loopyard.now() + @ttl_ms}
      {:reply, {:ok, digits}, Map.put(state, digits, entry)}
    end
  end

  def handle_call(:from_app, _from, state) do
    state = expire(state)

    found =
      state
      |> Enum.filter(fn {_digits, entry} -> entry.info[:via] == :app end)
      |> Enum.sort_by(fn {_digits, entry} -> entry.until end)
      |> Enum.map(fn {digits, entry} -> {digits, entry.info, entry.pid} end)

    {:reply, found, state}
  end

  def handle_call({:waiting, digits}, _from, state) do
    state = expire(state)
    {:reply, state[digits] && state[digits].info, state}
  end

  def handle_call({:allow, digits, person}, _from, state) do
    state = expire(state)

    case Map.pop(state, digits) do
      {nil, state} ->
        {:reply, :error, state}

      {entry, state} ->
        Process.demonitor(entry.ref, [:flush])
        code = Links.mint("device", %{person_id: person.id}, 60_000)
        send(entry.pid, {:paired, code})
        {:reply, :ok, state}
    end
  end

  def handle_call({:refuse, digits}, _from, state) do
    case Map.pop(state, digits) do
      {nil, state} ->
        {:reply, :error, state}

      {entry, state} ->
        Process.demonitor(entry.ref, [:flush])
        send(entry.pid, :refused)
        {:reply, :ok, state}
    end
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state),
    do: {:noreply, Map.reject(state, fn {_digits, entry} -> entry.ref == ref end)}

  def handle_info(:sweep, state) do
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, expire(state)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp expire(state) do
    now = Loopyard.now()

    {gone, kept} = Enum.split_with(state, fn {_digits, entry} -> entry.until <= now end)

    # Its page is told, so it does not go on showing digits nobody can allow.
    for {_digits, entry} <- gone do
      Process.demonitor(entry.ref, [:flush])
      send(entry.pid, :expired)
    end

    Map.new(kept)
  end

  defp fresh(state) do
    digits =
      :rand.uniform(1_000_000) |> Kernel.-(1) |> Integer.to_string() |> String.pad_leading(6, "0")

    if Map.has_key?(state, digits), do: fresh(state), else: digits
  end
end
