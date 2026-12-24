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

  Nothing is kept on disk. A request ends when it is allowed, or after
  five minutes; at most fifty wait at once, so a stranger opening sign-in
  pages cannot fill memory.

  A page's connection comes and goes (a phone locks, a network changes),
  so a request is the device's, not the page's: it carries a `ticket`
  kept in the device's own session. A page that comes back with that
  ticket (`resume/2`) is the same request, with the same digits, and an
  Allow that came while it was away is kept for it for a minute.
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: :any

  require Logger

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
  def request(pid, info, ticket \\ nil, page \\ nil) do
    answer = GenServer.call(__MODULE__, {:request, pid, info, ticket, page})

    Loopyard.SignInLog.note(
      if(answer == :busy, do: "code-busy", else: "code-asked"),
      name: info[:name],
      from: info[:ip],
      via: info[:via]
    )

    answer
  end

  @doc """
  The page `pid` came back with the `ticket` of a request: `{:waiting,
  digits, info}` (it is that request again, and is told what happens to it),
  `{:paired, code, digits}` (it was allowed while away), or `:none`.
  """
  def resume(ticket, page \\ nil, pid)
  def resume(nil, _page, _pid), do: :none
  def resume(ticket, page, pid), do: GenServer.call(__MODULE__, {:resume, ticket, page, pid})

  @doc "The device waiting under `digits`, or nil."
  def waiting(digits), do: GenServer.call(__MODULE__, {:waiting, clean(digits)})

  @doc """
  The devices waiting that came by the Loopyard app (`info.via == :app`),
  and those that came by `person_id`'s own Add a device link, oldest
  first, as `{digits, info, pid}`: a page opened after they asked shows
  them all the same.
  """
  def from_app(person_id \\ nil), do: GenServer.call(__MODULE__, {:from_app, person_id})

  @doc "Let the device waiting under `digits` in as `person`. `:ok` or `:error`."
  def allow(digits, %Person{} = person) do
    answer = GenServer.call(__MODULE__, {:allow, clean(digits), person})
    Loopyard.SignInLog.note("code-allowed", by: person.id, answer: answer)
    answer
  end

  @doc """
  Turn the device waiting under `digits` away. It is told `{:refused,
  why}` (`:denied`, or `:other_allowed` when another device was allowed
  instead), and its code stops meaning anything.
  """
  def refuse(digits, why \\ :denied) when why in [:denied, :other_allowed] do
    answer = GenServer.call(__MODULE__, {:refuse, clean(digits), why})
    Loopyard.SignInLog.note("code-refused", why: why, answer: answer)
    answer
  end

  defp clean(digits), do: digits |> to_string() |> String.replace(~r/\D/, "")

  @impl true
  def init(nil) do
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{}}
  end

  # How long a request waits for its page to come back.
  @away_ms 90_000

  # Waiting at once from one address that is not the relay.
  @most_per_address 10

  # Allowed while its page was away: kept for the page coming back.
  @paired_ms 60_000

  @impl true
  def handle_call({:request, pid, info, ticket, page}, from, state) do
    state = expire(state)

    # The same page asking again, or the device asking again after its
    # page went: the same request, not another. While its page is still
    # open, though, the request stays with it: another page with the same
    # ticket (another tab, a reload while the old one hangs on, someone
    # holding a copy of the session) gets a request of its own.
    case ticket && pick(state, ticket, page) do
      {digits, entry} -> {:reply, {:ok, digits}, rebind(state, digits, entry, pid, page)}
      nil -> request(pid, info, ticket, page, from, state)
    end
  end

  def handle_call({:resume, ticket, page, pid}, _from, state) do
    state = expire(state)
    stash = {:paired, ticket, page}

    cond do
      # Allowed while it was away: for that very page coming back (`page`,
      # signed into it when it was first served), once. Another page of
      # the same session, a copy of it included, is not given it.
      page != nil and is_map_key(state, stash) ->
        %{code: code, digits: digits} = state[stash]
        {:reply, {:paired, code, digits}, Map.delete(state, stash)}

      # The same page back (its connection dropped and came again: the old
      # one may not have noticed yet), or its page is gone and this one
      # takes its place.
      found = pick(state, ticket, page) ->
        {digits, entry} = found
        {:reply, {:waiting, digits, entry.info}, rebind(state, digits, entry, pid, page)}

      true ->
        {:reply, :none, state}
    end
  end

  def handle_call({:from_app, person_id}, _from, state) do
    state = expire(state)

    found =
      state
      |> asking()
      |> Enum.filter(fn {_digits, entry} ->
        # The app's own asking is anyone's to see; one that came by a
        # person's link is that person's only.
        ((entry.info[:via] == :app and is_nil(entry.info[:for])) or
           (person_id != nil and entry.info[:for] == person_id)) and
          entry.pid
      end)
      |> Enum.sort_by(fn {_digits, entry} -> entry.until end)
      |> Enum.map(fn {digits, entry} -> {digits, entry.info, entry.pid} end)

    {:reply, found, state}
  end

  def handle_call({:waiting, digits}, _from, state) do
    state = expire(state)

    case state[digits] do
      %{pid: pid, info: info} when is_pid(pid) -> {:reply, info, state}
      _ -> {:reply, nil, state}
    end
  end

  def handle_call({:allow, digits, person}, _from, state) do
    state = expire(state)

    case Map.pop(state, digits) do
      {%{pid: pid} = entry, rest} when is_pid(pid) and not is_map_key(entry, :code) ->
        case mint(person) do
          nil ->
            # Still waiting, to be allowed again.
            {:reply, :error, state}

          code ->
            Process.demonitor(entry.ref, [:flush])
            send(pid, {:paired, code})

            # Kept under its ticket, for its own page if that is coming back.
            rest =
              if entry.ticket && entry[:page],
                do:
                  Map.put(rest, {:paired, entry.ticket, entry[:page]}, %{
                    code: code,
                    digits: digits,
                    ticket: entry.ticket,
                    page: entry[:page],
                    until: Loopyard.now() + @paired_ms
                  }),
                else: rest

            {:reply, :ok, rest}
        end

      {entry, _} when is_map(entry) ->
        # Its page is away: nobody is looking at its digits to compare.
        {:reply, :error, state}

      {nil, state} ->
        {:reply, :error, state}
    end
  end

  def handle_call({:refuse, digits, why}, _from, state) do
    case Map.pop(state, digits) do
      {%{info: _} = entry, state} ->
        if entry.ref, do: Process.demonitor(entry.ref, [:flush])
        if entry.pid, do: send(entry.pid, {:refused, why})
        {:reply, :ok, state}

      {_, state} ->
        {:reply, :error, state}
    end
  end

  defp request(pid, info, ticket, page, _from, state) do
    state = expire(state)

    # Anyone on the internet can ask through the relay, so those asking
    # that way share part of the places: they cannot take them all from a
    # device at home.
    asking = asking(state)
    relayed = Enum.count(asking, fn {_digits, entry} -> entry.info[:ip] == "relay" end)

    # Nor can one address on the network take them all: a few each. Not
    # this computer's own (a proxy in front, the relay's client), which
    # every device behind it would share.
    same_ip =
      Enum.count(asking, fn {_digits, entry} ->
        info[:ip] not in [nil, "relay", "127.0.0.1", "::1"] and entry.info[:ip] == info[:ip]
      end)

    # Which of the limits is met, if any, and so whose place would help.
    crowd =
      cond do
        same_ip >= @most_per_address ->
          fn entry -> entry.info[:ip] == info[:ip] end

        info[:ip] == "relay" and relayed >= @most_relayed ->
          fn entry -> entry.info[:ip] == "relay" end

        length(asking) >= @most ->
          fn _entry -> true end

        true ->
          nil
      end

    # Full, but with a request whose page has left: the oldest of those
    # gives up its place to a device that is here.
    gone =
      crowd &&
        asking
        |> Enum.filter(fn {_digits, entry} -> entry.pid == nil and crowd.(entry) end)
        |> Enum.min_by(fn {_digits, entry} -> entry.until end, fn -> nil end)

    cond do
      gone ->
        request(pid, info, ticket, page, nil, Map.delete(state, elem(gone, 0)))

      crowd ->
        {:reply, :busy, state}

      true ->
        digits = fresh(state)

        entry = %{
          pid: pid,
          ref: Process.monitor(pid),
          info: info,
          ticket: ticket,
          page: page,
          until: Loopyard.now() + @ttl_ms
        }

        {:reply, {:ok, digits}, Map.put(state, digits, entry)}
    end
  end

  # The waiting request of `ticket` that `page` may take: its own, else
  # one whose page has gone. Never one another open page is showing.
  defp pick(state, ticket, page) do
    mine =
      Enum.filter(asking(state), fn {_digits, entry} ->
        entry.ticket != nil and Plug.Crypto.secure_compare(entry.ticket, ticket)
      end)

    Enum.find(mine, fn {_digits, entry} -> same_page?(entry, page) end) ||
      Enum.find(mine, fn {_digits, entry} -> away?(entry) end)
  end

  # A page (again) for a waiting request: told what happens to it.
  defp rebind(state, digits, entry, pid, page) do
    if entry.ref, do: Process.demonitor(entry.ref, [:flush])
    Map.put(state, digits, Map.merge(entry, %{pid: pid, ref: Process.monitor(pid), page: page}))
  end

  defp same_page?(entry, page), do: page != nil and entry[:page] == page

  # A failure to make the link (a full disk) answers :error rather than
  # taking this process, and what restarts after it, down.
  defp mint(person) do
    Links.mint("device", %{person_id: person.id}, @paired_ms)
  rescue
    error ->
      Logger.error("pairing: could not make a sign-in link: #{Exception.message(error)}")
      nil
  end

  # Its page has gone, or is going (its :DOWN not read yet).
  defp away?(%{pid: nil}), do: true
  defp away?(%{pid: pid}), do: not Process.alive?(pid)

  defp asking(state), do: Enum.filter(state, fn {_key, entry} -> is_map_key(entry, :info) end)

  @impl true
  # Its page went: the request waits for it to come back (it keeps its
  # place and its digits until it runs out), but nobody can allow it
  # meanwhile, since nobody is looking at its digits. Without a ticket
  # nothing could bring it back, so it ends.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    state =
      Enum.reduce(state, state, fn
        {digits, %{ref: ^ref, ticket: nil}}, acc ->
          Map.delete(acc, digits)

        {digits, %{ref: ^ref} = entry}, acc ->
          # It keeps its place for a page coming back, but not for long:
          # places held by pages that left are not kept from devices here.
          until = min(entry.until, Loopyard.now() + @away_ms)
          Map.put(acc, digits, %{entry | pid: nil, ref: nil, until: until})

        _, acc ->
          acc
      end)

    {:noreply, state}
  end

  def handle_info(:sweep, state) do
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, expire(state)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp expire(state) do
    now = Loopyard.now()

    {gone, kept} = Enum.split_with(state, fn {_key, entry} -> entry.until <= now end)

    # Its page is told, so it does not go on showing digits nobody can allow.
    for {_key, %{info: _} = entry} <- gone do
      if entry.ref, do: Process.demonitor(entry.ref, [:flush])
      if entry.pid, do: send(entry.pid, :expired)
    end

    Map.new(kept)
  end

  defp fresh(state) do
    digits =
      :rand.uniform(1_000_000) |> Kernel.-(1) |> Integer.to_string() |> String.pad_leading(6, "0")

    if Map.has_key?(state, digits), do: fresh(state), else: digits
  end
end
