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

      <%!-- Where it stops, step by step. This page loading is itself the
      proof of the first two; the app checks the key before anything is
      sent, so in the app the third is proven too. --%>
      <section id="trouble-steps" class="pt-apart">
        <h2 class="text-lead font-semibold">Where it stops</h2>
        <Flow.steps class="pt-mid">
          <Flow.step n={1} now={now(assigns)} title="This device is online">
            Open any website. If none loads, fix this device's network first.
          </Flow.step>
          <Flow.step n={2} now={now(assigns)} title="It reaches your Loopyard">
            You're reading this, so it does, at {@host}.
          </Flow.step>
          <Flow.step n={3} now={now(assigns)} title="It's your Loopyard">
            <%= if @app? do %>
              The app checked this already: it only opens a Loopyard whose key it knows. The key ends …{@key_tail}; <strong class="font-semibold">Add a device</strong>, on the computer Loopyard runs on, shows the same.
            <% else %>
              A browser can't check this by itself, and a page can say anything, so compare at the source: on the computer Loopyard runs on,
              <strong class="font-semibold">Add a device</strong>
              shows its key. The Loopyard app checks it for you.
            <% end %>
          </Flow.step>
          <Flow.step n={4} now={now(assigns)} title="This device is allowed">
            Go back, press Connect, and allow it from a device that's signed in.
          </Flow.step>
        </Flow.steps>
        <p :if={@app?} class={["pt-major text-body", quiet_class()]}>
          If this page won't load at all, the app's <strong class="font-semibold">Check connection</strong>, beside this Loopyard in the list of servers, tries each of its addresses in turn and says where it stops.
        </p>
      </section>

      <section :if={@app?} id="trouble-ways" class="pt-apart">
        <h2 class="text-lead font-semibold">Try another way</h2>
        <p class={["pt-minor text-body", quiet_class()]}>
          Directly works on the same network as the computer Loopyard runs on. The relay works from anywhere, once remote access is on. Trying one doesn't change how the app connects next time.
        </p>
        <div class="flex flex-wrap gap-mid pt-mid">
          <a id="trouble-direct" href={try_way("direct")} class={button_class(:plain)}>
            Try directly
          </a>
          <a :if={@relay?} id="trouble-relay" href={try_way("relay")} class={button_class(:plain)}>
            Try the relay
          </a>
        </div>
      </section>

      <section id="trouble-computer" class="pt-apart">
        <h2 class="text-lead font-semibold">At the computer Loopyard runs on</h2>
        <p class={["pt-minor text-body", quiet_class()]}>
          Run this in Terminal. It opens Loopyard there, signed in, and from there
          <strong class="font-semibold">Add a device</strong>
          lets this one in.
        </p>
        <%!-- Where this Loopyard keeps its files is said only on its own computer. --%>
        <.code text={Loopyard.CLI.command("open", home?: @here?)} class="mt-mid" />
      </section>

      <a href={~p"/welcome"} id="trouble-back" class={[button_class(:primary), "mt-apart w-full"]}>
        Back to Connect
      </a>
    </Flow.page>
    """
  end

  # Said to the app, which looks for that way once, without keeping it as
  # how to reach this Loopyard, and comes back here: it already knows this
  # Loopyard's addresses and key, and uses any of them only where that key
  # answers.
  defp try_way(way),
    do: "loopyard://route?" <> URI.encode_query(%{"try" => way, "page" => "/welcome"})

  # The step it stops at. Reading this page proves the first two; in the
  # app, which refuses any other key before sending anything, the third.
  defp now(%{signed_in?: true}), do: 5
  defp now(%{app?: true, secure?: true}), do: 4
  defp now(_assigns), do: 3
end
