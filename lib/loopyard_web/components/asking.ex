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

  # How long a device's code is on the screen before Allow can be pressed:
  # long enough to look from one screen to the other.
  @hold 2_500

  @doc """
  A device asking, to be listed: `info` (`name`, `kind`, `ip`), its digits
  and the page waiting for it. Its Allow waits `#{@hold}` ms: the process
  listing it is sent `{:asking_ready, digits}` then, and passes it to
  `ready/2`.
  """
  def entry(info, digits, pid) do
    Process.send_after(self(), {:asking_ready, digits}, @hold)
    Map.merge(info, %{digits: digits, pid: pid, ready: false})
  end

  @doc "The entries, with the one showing `digits` now able to be allowed."
  def ready(entries, digits),
    do: Enum.map(entries, &if(&1.digits == digits, do: Map.put(&1, :ready, true), else: &1))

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
            phx-value-n={n}
            disabled={!ready?(entry)}
            id={"asking-#{n}-allow"}
          >
            Allow
          </.button>
          <.button phx-click="deny" phx-value-n={n} id={"asking-#{n}-deny"}>Not mine</.button>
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
  Which of `entries` an Allow or a Not mine is for: the one at `n` (its own
  button), or the one showing the digits typed. An Allow only once its
  code has been on the screen a moment (or was typed here).
  """
  def pick(entries, %{"n" => n}, kind) do
    with {n, ""} <- Integer.parse(to_string(n)),
         %{} = entry <- Enum.at(entries, n),
         true <- kind == :deny or ready?(entry) do
      entry
    else
      _ -> nil
    end
  end

  def pick(entries, %{"digits" => typed}, _kind) do
    clean = String.replace(to_string(typed), ~r/\D/, "")
    Enum.find(entries, &(&1.digits == clean))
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
