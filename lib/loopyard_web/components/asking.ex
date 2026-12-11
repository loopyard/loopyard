defmodule LoopyardWeb.Asking do
  @moduledoc """
  A device waiting to be let in, as shown beside Allow: what it is, where
  it asks from, and the code its screen shows, to be checked against the
  device in your hand. Used wherever a sign-in is approved (Add a device,
  Remote access), so it looks and reads the same in both.
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look, only: [tone_class: 1]
  import LoopyardWeb.UI, only: [button: 1]

  @doc """
  Where a device that came by the Loopyard app says it is waiting
  (`LoopyardWeb.WelcomeLive`): the app keeps only an address from the link
  it opened, so there is no link to tie its asking to.
  """
  def topic, do: "asking:app"

  attr :entries, :list, required: true, doc: "maps: `digits`, `name`, `ip`"

  def cards(assigns) do
    ~H"""
    <div
      :for={entry <- @entries}
      id={"asking-" <> entry.digits}
      class="mt-4 rounded-xl p-4 ring-1 ring-black/10 dark:ring-white/15"
    >
      <p class="text-lead font-semibold text-neutral-900 dark:text-white">
        {entry.name}{from(entry[:ip])}
      </p>
      <p class="literal pt-1 text-hero font-semibold tracking-[0.15em] text-neutral-900 dark:text-white">
        {spaced(entry.digits)}
      </p>
      <div class="flex gap-8 pt-4">
        <.button kind={:primary} phx-click="allow" phx-value-digits={entry.digits}>Allow</.button>
        <.button phx-click="deny" phx-value-digits={entry.digits}>Not mine</.button>
      </div>
    </div>
    <p :if={length(@entries) > 1} class={["pt-3 text-meta", tone_class(:warn)]}>
      More than one device is asking. Allow only the one in your hand.
    </p>
    """
  end

  # Where a device asks from, unless it is this computer itself.
  defp from(nil), do: ""
  defp from("relay"), do: ", through remote access"
  defp from(ip) when ip in ["127.0.0.1", "::1"], do: ", on this computer"
  defp from(ip), do: " at " <> ip

  @doc "Six digits as two groups of three."
  def spaced(digits), do: String.slice(digits, 0, 3) <> " " <> String.slice(digits, 3, 3)
end
