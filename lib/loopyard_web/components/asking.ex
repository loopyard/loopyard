defmodule LoopyardWeb.Asking do
  @moduledoc """
  A device or a machine waiting to be let in, as shown beside Allow: what
  it is, where it asks from, and what to check it by. A device shows its
  code, to be checked against the device in your hand: anyone can ask, so
  the code is the check. A machine asks only with a command an owner was
  given, and its request is bound to the key that asked, so it is one
  glance: what it is, from where, and in one quiet line the end of its
  key, as Terminal there printed it, for a second look. Used wherever a
  device's sign-in or a machine's join is approved (Add a device, Remote
  access, Add a machine, Machines), so it looks and reads the same in all.

  An entry is known by its digits (a device) or its `id` (a machine's
  request), never by its place in the list.
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look, only: [tone_class: 1, quiet_class: 0, inset_class: 0]
  import LoopyardWeb.UI, only: [button: 1]
  import LoopyardWeb.UI.Display, only: [line_icon: 1]
  alias LoopyardWeb.Flow

  @doc """
  Where a device that came by the Loopyard app says it is waiting
  (`LoopyardWeb.WelcomeLive`): the app keeps only an address from the link
  it opened, so there is no link to tie its asking to.
  """
  def topic, do: "asking:app"

  @doc "Where requests that came by `person_id`'s own Add a device link are announced."
  def topic(person_id), do: "asking:for:" <> person_id

  @doc """
  Hear whatever `me` (a person's id, or nil) could be asked to let in: a
  device asking, and a machine asking to join (`Loopyard.Machines`). Read
  what is asking now with `waiting/1`.
  """
  def subscribe(me) do
    Loopyard.subscribe(topic())
    if me, do: Loopyard.subscribe(topic(me))
    Loopyard.Machines.subscribe()
  end

  @doc """
  What is asking now that `me` can answer, as the column says it
  (`LoopyardWeb.UI.Rail.rail_asking/1`): each device waiting to be let in
  (`%{digits:, name:, relayed:}`; its waiting process is monitored by the
  caller, so its going is heard as `:DOWN`), then, for an owner, each
  machine asking to join (`%{id:, name:, tail:}`).
  """
  def waiting(me) do
    devices =
      for {digits, info, pid} <- Loopyard.Pairing.from_app(me) do
        if pid, do: Process.monitor(pid)
        %{digits: digits, name: info[:name] || "A device", relayed: info[:ip] == "relay"}
      end

    machines =
      if me && Loopyard.People.owner?(Loopyard.People.get(me)) do
        for request <- Loopyard.Machines.requests() do
          %{id: request.id, name: request.name, tail: Loopyard.Pin.tail(request.key)}
        end
      else
        []
      end

    devices ++ machines
  end

  @doc """
  How long a code is on the screen, where it is, before its Allow can be
  pressed: long enough to look from one screen to the other.
  """
  def hold, do: Application.get_env(:loopyard, :asking_hold_ms, 2_500)

  @doc """
  A device asking, to be listed: `info` (`name`, `kind`, `ip`), its digits
  and the page waiting for it. Its Allow waits `hold/0`: the process
  listing it is sent `{:asking_ready, digits, mark}`, to pass to `ready/3`.
  """
  def entry(info, digits, pid), do: arm(Map.merge(info, %{digits: digits, pid: pid}))

  @doc """
  `entries` with `new` listed at the end, or without the card of `pid`
  gone. A new card goes at the bottom, which moves no other. A card that
  goes moves every one below it up, under a different finger: each of
  those waits again before its Allow can be pressed. (Only those: a
  stranger asking and going again and again keeps no other card waiting.)
  """
  def add(entries, new) do
    entries |> drop(&(key(&1) == key(new))) |> Kernel.++([new])
  end

  def gone(entries, pid), do: drop(entries, &(&1.pid == pid))

  @doc """
  The machines asking (`Loopyard.Machines.requests/0`) as entries: those
  already listed keep their place and their wait, new ones go at the end,
  and those answered or run out go (`add/2`, `gone/2`).
  """
  def machines(entries, requests) do
    ids = MapSet.new(requests, & &1.id)

    kept =
      Enum.reduce(entries, entries, fn entry, acc ->
        if MapSet.member?(ids, key(entry)), do: acc, else: drop(acc, &(key(&1) == key(entry)))
      end)

    listed = MapSet.new(kept, &key/1)

    Enum.reduce(requests, kept, fn request, acc ->
      if MapSet.member?(listed, request.id), do: acc, else: add(acc, machine(request))
    end)
  end

  # A machine's request as a card: what helps a person decide, and the
  # key's end Terminal printed there.
  defp machine(request) do
    arm(%{
      id: request.id,
      kind: "machine",
      name: request.name,
      server: Loopyard.name(),
      what: Enum.filter([request.model, request.system], & &1),
      how:
        case request.via do
          "relayed" -> "Through the relay"
          _ -> if request.from, do: "Direct, from " <> request.from, else: "Direct"
        end,
      at: request.created_at,
      tail: Loopyard.Pin.tail(request.key),
      again: request.machine_id && Loopyard.Machines.get(request.machine_id)
    })
  end

  defp key(%{id: id}), do: id
  defp key(%{digits: digits}), do: digits

  defp drop(entries, gone?) do
    case Enum.find_index(entries, gone?) do
      nil ->
        entries

      at ->
        {above, [_ | below]} = Enum.split(entries, at)
        above ++ Enum.map(below, &if(&1[:typed], do: &1, else: arm(&1)))
    end
  end

  defp arm(entry) do
    mark = make_ref()
    Process.send_after(self(), {:asking_ready, key(entry), mark}, hold())
    Map.merge(entry, %{ready: false, mark: mark})
  end

  @doc "The entries, with the one showing `digits` (or of `id`) able to be allowed, if `mark` is its latest wait."
  def ready(entries, digits, mark) do
    Enum.map(entries, fn entry ->
      if key(entry) == digits and entry[:mark] == mark,
        do: Map.put(entry, :ready, true),
        else: entry
    end)
  end

  attr :entries, :list,
    required: true,
    doc: "maps from `entry/3` or `machines/2`, or with `typed` once its digits were typed here"

  attr :wrong, :string, default: nil

  attr :allow, :boolean,
    default: true,
    doc: "whoever looks may answer; a member looking at machines may not, and is told who can"

  @doc """
  The devices or machines asking, each with what to check it by and its
  own Allow. Whoever allows compares the two screens: a device somewhere
  else, asking at the same moment (anyone can ask), shows other digits
  than the one in their hand, and another machine another key's end than
  Terminal printed. Allow waits a moment after a card appears, so it is
  looked at before it is pressed.
  """
  def cards(assigns) do
    assigns =
      assign(assigns,
        rows: Enum.with_index(assigns.entries),
        machines?: Enum.any?(assigns.entries, &(&1[:kind] == "machine"))
      )

    ~H"""
    <div :if={@entries != []} id="asking" class="mt-mid space-y-mid">
      <div
        :for={{entry, n} <- @rows}
        id={"asking-#{n}"}
        class="rounded-xl p-mid ring-1 ring-black/10 dark:ring-white/15"
      >
        <div class="flex items-center gap-mid">
          <span class={[
            "flex h-10 w-10 flex-none items-center justify-center rounded-full",
            inset_class()
          ]}>
            <.line_icon name={icon(entry[:kind])} class="h-5 w-5" />
          </span>
          <div class="min-w-0">
            <p
              :if={entry[:kind] != "machine"}
              class="truncate text-lead font-semibold text-neutral-900 dark:text-white"
            >
              {entry.name}
            </p>
            <p
              :if={entry[:kind] == "machine"}
              class="text-lead font-semibold text-neutral-900 dark:text-white"
            >
              {entry.name} is asking to join {entry.server}
            </p>
            <p :if={entry[:kind] != "machine"} class={["truncate text-meta", quiet_class()]}>
              {from(entry[:ip])}
            </p>
          </div>
        </div>
        <%!-- A machine: one glance. What it is and how it came, then its
        key's end as a second look, beside the words Terminal there says. --%>
        <p :if={entry[:kind] == "machine"} class={["pt-near text-meta", quiet_class()]}>
          {Enum.join(
            entry.what ++ [entry.how, "asked " <> LoopyardWeb.UI.Words.ago(entry.at)],
            " · "
          )}
        </p>
        <p :if={entry[:kind] == "machine" && entry.again} class="pt-minor text-meta">
          To set up {entry.again.name} again, with a new key
        </p>
        <p
          :if={entry[:kind] == "machine"}
          id={"asking-#{n}-key"}
          class={["pt-minor text-meta", quiet_class()]}
        >
          Its key ends <span class="literal">{entry.tail}</span>, as Terminal there shows.
        </p>
        <Flow.code
          :if={entry[:kind] != "machine"}
          id={"asking-#{n}-digits"}
          digits={entry.digits}
          class="mt-major"
        />
        <p :if={entry[:kind] != "machine"} class="pt-mid text-body">
          Does your {thing(entry[:kind])} show this code?
        </p>
        <p :if={!@allow} class={["pt-mid text-body", quiet_class()]}>
          Waiting for an owner to allow it.
        </p>
        <div :if={@allow} class="flex items-center justify-between gap-apart pt-major">
          <.button
            kind={:primary}
            phx-click="allow"
            phx-value-code={key(entry)}
            disabled={!ready?(entry)}
            id={"asking-#{n}-allow"}
          >
            Allow
          </.button>
          <.button phx-click="deny" phx-value-code={key(entry)} id={"asking-#{n}-deny"}>
            Not mine
          </.button>
        </div>
      </div>
      <p :if={@wrong} id="asking-wrong" class={["text-meta", tone_class(:warn)]}>{@wrong}</p>
      <p
        :if={@allow and length(@entries) > 1 and !@machines?}
        class={["text-meta", tone_class(:warn)]}
      >
        More than one device is asking. Allow only the one showing the code on the screen in your hand.
      </p>
      <p :if={@allow and length(@entries) > 1 and @machines?} class={["text-meta", tone_class(:warn)]}>
        More than one machine is asking. Allow only the one whose key ending Terminal shows on the Mac you are adding.
      </p>
    </div>
    """
  end

  @doc "What to say when an Allow is for no device that is asking."
  def wrong, do: "That device is no longer asking. Have it ask again."

  @doc """
  Which of `entries` an Allow or a Not mine is for: the card showing the
  code its button names, never a position in the list, which a card
  coming or going would move under the finger. An Allow only once that
  card has been where it is a moment (`hold/0`), or was typed here.
  """
  def pick(entries, %{"code" => code}, kind) when is_binary(code) do
    with %{} = entry <- Enum.find(entries, &(key(&1) == code)),
         true <- kind == :deny or ready?(entry) do
      entry
    else
      _ -> nil
    end
  end

  def pick(_entries, _params, _kind), do: nil

  defp ready?(entry), do: entry[:typed] == true or entry[:ready] == true

  defp icon("phone"), do: :phone
  defp icon("tablet"), do: :tablet
  defp icon(_kind), do: :laptop

  defp thing("phone"), do: "phone"
  defp thing("tablet"), do: "tablet"
  defp thing("computer"), do: "computer"
  defp thing(_), do: "other device"

  # Where a device asks from, unless it is this computer itself.
  defp from(nil), do: "Asking now"
  defp from("relay"), do: "Asking through the relay"
  defp from(ip) when ip in ["127.0.0.1", "::1"], do: "Asking on this computer"
  defp from(ip), do: "Asking from " <> ip

  @doc "Six digits as two groups of three."
  def spaced(digits), do: String.slice(digits, 0, 3) <> " " <> String.slice(digits, 3, 3)
end
