defmodule LoopyardWeb.TroubleHTML do
  @moduledoc "The page `LoopyardWeb.TroubleController` draws."
  use LoopyardWeb, :html

  def show(assigns) do
    ~H"""
    <Flow.page id="trouble">
      <Flow.head title="Trouble connecting">
        <p>What your Loopyard sees of this device right now, and the ways back in.</p>
      </Flow.head>

      <Flow.server
        id="trouble-server"
        host={@host}
        way={
          cond do
            @relayed? -> :relay
            @here? -> :here
            true -> :direct
          end
        }
        key_tail={@secure? && @key_tail}
        class="mt-major"
      />

      <dl
        :if={@app?}
        id="trouble-app"
        class="mt-mid space-y-near rounded-xl p-mid text-body ring-1 ring-black/10 dark:ring-white/15"
      >
        <div class="flex items-baseline justify-between gap-mid">
          <dt class={quiet_class()}>This app</dt>
          <dd id="trouble-allowed" class="font-semibold">
            {if @allowed?, do: "Allowed here before", else: "Not allowed here yet"}
          </dd>
        </div>
        <div :if={@allowed?} class="flex items-baseline justify-between gap-mid">
          <dt class={quiet_class()}>Its saved sign-in</dt>
          <dd id="trouble-pass" class={["font-semibold", !@pass? && @allowed? && tone_class(:warn)]}>
            {if @pass?, do: "Brought", else: "Missing"}
          </dd>
        </div>
      </dl>

      <%!-- The one case the facts above explain by themselves. --%>
      <Flow.problem
        :if={@app? and @allowed? and !@pass? and !@signed_in?}
        id="trouble-lost"
        title="This app lost its saved sign-in"
        class="mt-major"
      >
        <p>
          It was allowed here, but arrived without the sign-in it keeps. Nothing on your Loopyard was removed. Go back, press Connect, and allow it again from a device that's signed in.
        </p>
        <p>
          When it was lost is in the sign-in log on the computer Loopyard runs on, in its folder under <span class="literal">logs/sign-in.log</span>.
        </p>
      </Flow.problem>

      <section :if={@app?} id="trouble-ways" class="pt-apart">
        <h2 class="text-lead font-semibold">Try another way</h2>
        <p class={["pt-minor text-body", quiet_class()]}>
          Direct works on the same network as the computer Loopyard runs on. The relay works from anywhere, once remote access is on.
        </p>
        <div class="flex flex-wrap gap-mid pt-mid">
          <a id="trouble-direct" href={route("direct")} class={button_class(:plain)}>
            Connect directly
          </a>
          <a :if={@relay?} id="trouble-relay" href={route("relay")} class={button_class(:plain)}>
            Connect through the relay
          </a>
          <a id="trouble-auto" href={route("auto")} class={button_class(:plain)}>
            Let the app choose
          </a>
        </div>
      </section>

      <section id="trouble-reach" class="pt-apart">
        <h2 class="text-lead font-semibold">If nothing loads</h2>
        <p class={["pt-minor text-body", quiet_class()]}>
          This page loading means this device reaches your Loopyard. When it doesn't, check that this device is online, that it's on the same Wi-Fi to connect directly, and that the computer Loopyard runs on is awake.
        </p>
      </section>

      <section id="trouble-computer" class="pt-apart">
        <h2 class="text-lead font-semibold">At the computer Loopyard runs on</h2>
        <p class={["pt-minor text-body", quiet_class()]}>
          Run this in Terminal. It opens Loopyard there, signed in, and from there
          <strong class="font-semibold">Add a device</strong>
          lets this one in.
        </p>
        <.code text={Loopyard.CLI.command("open")} class="mt-mid" />
      </section>

      <a href={~p"/welcome"} id="trouble-back" class={[button_class(:primary), "mt-apart w-full"]}>
        Back to Connect
      </a>
    </Flow.page>
    """
  end

  # Said to the app, which keeps how to reach this Loopyard and comes back
  # here: it already knows this Loopyard's addresses and key, and uses any
  # of them only where that key answers.
  defp route(mode),
    do: "loopyard://route?" <> URI.encode_query(%{"mode" => mode, "page" => "/welcome"})
end
