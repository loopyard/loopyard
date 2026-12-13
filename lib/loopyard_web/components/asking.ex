defmodule LoopyardWeb.Asking do
  @moduledoc """
  A device waiting to be let in, as shown beside Allow: what it is, where
  it asks from, and the code its screen shows, to be checked against the
  device in your hand. Used wherever a sign-in is approved (Add a device,
  Remote access), so it looks and reads the same in both.
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look, only: [tone_class: 1]
  import LoopyardWeb.UI, only: [button: 1, field: 1, input: 1]

  @doc """
  Where a device that came by the Loopyard app says it is waiting
  (`LoopyardWeb.WelcomeLive`): the app keeps only an address from the link
  it opened, so there is no link to tie its asking to.
  """
  def topic, do: "asking:app"

  attr :entries, :list,
    required: true,
    doc: "maps: `digits`, `name`, `ip`, and `typed` once its digits were typed here"

  attr :wrong, :string, default: nil

  @doc """
  The devices asking, and the way to allow one: type the six digits it
  shows. The digits are never shown here. Whoever allows must read them
  off the device in their hand, so a device that is somewhere else, asking
  at the same moment (anyone can ask), cannot be allowed by a tap on the
  wrong card: its digits are on a screen the person allowing cannot see.
  A device whose digits were already typed (`typed`) has its own Allow.
  """
  def cards(assigns) do
    assigns = assign(assigns, :rows, Enum.with_index(assigns.entries))

    ~H"""
    <div
      :if={@entries != []}
      id="asking"
      class="mt-mid rounded-xl p-mid ring-1 ring-black/10 dark:ring-white/15"
    >
      <div
        :for={{entry, n} <- @rows}
        id={"asking-#{n}"}
        class="flex flex-wrap items-center justify-between gap-x-major gap-y-near pb-mid"
      >
        <p class="text-lead font-semibold text-neutral-900 dark:text-white">
          {entry.name}{from(entry[:ip])}
        </p>
        <div class="flex gap-mid">
          <.button :if={entry[:typed]} kind={:primary} phx-click="allow" phx-value-n={n}>
            Allow
          </.button>
          <.button phx-click="deny" phx-value-n={n}>Not mine</.button>
        </div>
      </div>
      <form :if={Enum.any?(@entries, &(!&1[:typed]))} id="asking-allow" phx-submit="allow">
        <.field label="The six digits on its screen">
          <div class="flex items-end gap-mid">
            <.input
              name="digits"
              inputmode="numeric"
              autocomplete="off"
              maxlength="7"
              placeholder="000 000"
              aria-label="Code"
            />
            <.button type="submit" kind={:primary}>Allow</.button>
          </div>
        </.field>
      </form>
      <p :if={@wrong} id="asking-wrong" class={["pt-mid text-meta", tone_class(:warn)]}>{@wrong}</p>
      <p :if={length(@entries) > 1} class={["pt-mid text-meta", tone_class(:warn)]}>
        More than one device is asking. Only the one whose digits you type is let in.
      </p>
    </div>
    """
  end

  @doc "What to say when digits typed to allow a device are on none of those asking."
  def wrong, do: "Those are not the digits on a device that is asking. Read them off its screen."

  @doc """
  Which of `entries` an Allow or a Not mine is for: the one at `n` (its own
  button), or the one showing the digits typed. Allowing by `n` is only for
  a device whose digits were typed already.
  """
  def pick(entries, %{"n" => n}, kind) do
    with {n, ""} <- Integer.parse(to_string(n)),
         %{} = entry <- Enum.at(entries, n),
         true <- kind == :deny or entry[:typed] == true do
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

  # Where a device asks from, unless it is this computer itself.
  defp from(nil), do: ""
  defp from("relay"), do: ", through remote access"
  defp from(ip) when ip in ["127.0.0.1", "::1"], do: ", on this computer"
  defp from(ip), do: " at " <> ip

  @doc "Six digits as two groups of three."
  def spaced(digits), do: String.slice(digits, 0, 3) <> " " <> String.slice(digits, 3, 3)
end
