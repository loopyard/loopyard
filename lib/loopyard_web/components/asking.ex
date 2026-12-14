defmodule LoopyardWeb.Asking do
  @moduledoc """
  A device waiting to be let in, as shown beside Allow: what it is, where
  it asks from, and the code its screen shows, to be checked against the
  device in your hand. Used wherever a sign-in is approved (Add a device,
  Remote access), so it looks and reads the same in both.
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
    entries |> drop(&(&1.digits == new.digits)) |> Kernel.++([new])
  end

  def gone(entries, pid), do: drop(entries, &(&1.pid == pid))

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
    Process.send_after(self(), {:asking_ready, entry.digits, mark}, hold())
    Map.merge(entry, %{ready: false, mark: mark})
  end

  @doc "The entries, with the one showing `digits` able to be allowed, if `mark` is its latest wait."
  def ready(entries, digits, mark) do
    Enum.map(entries, fn entry ->
      if entry.digits == digits and entry[:mark] == mark,
        do: Map.put(entry, :ready, true),
        else: entry
    end)
  end

  attr :entries, :list,
    required: true,
    doc: "maps from `entry/3`, or with `typed` once its digits were typed here"

  attr :wrong, :string, default: nil

  @doc """
  The devices asking, each with the code its own screen shows and its own
  Allow. Whoever allows compares the two screens: a device somewhere else,
  asking at the same moment (anyone can ask), shows other digits than the
  one in their hand. Allow waits a moment after a code appears, so it is
  looked at before it is pressed.
  """
  def cards(assigns) do
    assigns = assign(assigns, :rows, Enum.with_index(assigns.entries))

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
            <p class="truncate text-lead font-semibold text-neutral-900 dark:text-white">
              {entry.name}
            </p>
            <p class={["truncate text-meta", quiet_class()]}>{from(entry[:ip])}</p>
          </div>
        </div>
        <Flow.code id={"asking-#{n}-digits"} digits={entry.digits} class="mt-major" />
        <p class="pt-mid text-body">
          Does your {thing(entry[:kind])} show this code?
        </p>
        <div class="flex items-center justify-between gap-apart pt-major">
          <.button
            kind={:primary}
            phx-click="allow"
            phx-value-code={entry.digits}
            disabled={!ready?(entry)}
            id={"asking-#{n}-allow"}
          >
            Allow
          </.button>
          <.button phx-click="deny" phx-value-code={entry.digits} id={"asking-#{n}-deny"}>
            Not mine
          </.button>
        </div>
      </div>
      <p :if={@wrong} id="asking-wrong" class={["text-meta", tone_class(:warn)]}>{@wrong}</p>
      <p :if={length(@entries) > 1} class={["text-meta", tone_class(:warn)]}>
        More than one device is asking. Allow only the one showing the code on the screen in your hand.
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
    with %{} = entry <- Enum.find(entries, &(&1.digits == code)),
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
