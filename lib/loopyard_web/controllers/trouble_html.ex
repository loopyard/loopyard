defmodule LoopyardWeb.TroubleHTML do
  @moduledoc "The page `LoopyardWeb.TroubleController` draws."
  use LoopyardWeb, :html

  def show(assigns) do
    other = other(assigns)

    # A controller's page: its assigns are a plain map.
    assigns =
      Map.merge(assigns, %{
        other: other,
        other_title: if(other == "relay", do: "Use the relay", else: "Connect directly"),
        other_way: if(other == "relay", do: "through the relay", else: "directly")
      })

    ~H"""
    <Flow.page id="trouble">
      <%!-- What is so, in a sentence. Reading this page at all means the
      device is online and reached the Loopyard; the app checked its key. --%>
      <Flow.head :if={@signed_in?} title="This device is signed in">
        <p>Nothing is wrong at this address.</p>
      </Flow.head>
      <Flow.head :if={!@signed_in?} title="Trouble connecting">
        <p id="trouble-state">
          This {@thing} reaches your Loopyard, but isn't signed in at this address. {why(assigns)}
        </p>
      </Flow.head>
      <a
        :if={@signed_in?}
        href={~p"/"}
        id="trouble-open"
        class={[button_class(:primary), "mt-major w-full"]}
      >
        Open Loopyard
      </a>

      <%!-- The ways back in, the likeliest first, one thing to do each. --%>
      <section :if={!@signed_in?} id="trouble-ways" class="pt-apart">
        <h2 class="text-lead font-semibold">Ways back in</h2>
        <Flow.steps class="pt-mid">
          <Flow.step :if={@other} n={1} title={@other_title}>
            <p id="trouble-other">
              You're connected {if @relayed?, do: "through the relay", else: "directly"}. If this {@thing} was signed in {@other_way}, it still is.
              <span :if={@other == "direct"}>
                Directly works on the same network as the computer Loopyard runs on.
              </span>
            </p>
            <a
              id={"trouble-" <> @other}
              href={try_way(@other)}
              class={[button_class(:plain), "mt-mid"]}
            >
              {@other_title}
            </a>
            <p class={["pt-minor text-meta", quiet_class()]}>
              The app stays that way until you quit it. Nothing saved changes.
            </p>
          </Flow.step>
          <Flow.step n={if @other, do: 2, else: 1} title="Allow it from a device that's signed in">
            <p>
              Press Connect on this {@thing}: it shows a code. Every device that's signed in shows
              <strong class="font-semibold">“is asking to connect”</strong>
              at the top of Loopyard. Open that, check the code matches, and press Allow.
            </p>
            <a href={~p"/welcome"} id="trouble-back" class={[button_class(:primary), "mt-mid"]}>
              Back to Connect
            </a>
          </Flow.step>
          <Flow.step n={if @other, do: 3, else: 2} title="No device signed in?">
            <p id="trouble-computer">
              At the computer Loopyard runs on, run this in Terminal. It opens Loopyard there, signed in, and that computer can then allow this {@thing}.
            </p>
            <%!-- Where this Loopyard keeps its files is said only on its own computer. --%>
            <.code text={Loopyard.CLI.command("open", home?: @here?)} class="mt-mid" />
          </Flow.step>
        </Flow.steps>
      </section>

      <%!-- What only the app knows: its servers, and how it reaches this one. --%>
      <Flow.this_app
        :if={@app}
        id="trouble-this-app"
        thing={@thing}
        servers={@servers?}
        class="pt-apart"
      />

      <%!-- For working out why: what arrived, as this Loopyard saw it. --%>
      <details id="trouble-details" class="pt-apart">
        <summary class={["cursor-pointer text-body", quiet_class()]}>What your Loopyard sees</summary>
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
          class="mt-mid"
        />
        <dl
          :if={@app}
          id="trouble-app"
          class="mt-mid space-y-near rounded-xl p-mid text-body ring-1 ring-black/10 dark:ring-white/15"
        >
          <div class="flex items-baseline justify-between gap-mid">
            <dt class={quiet_class()}>This copy of the app</dt>
            <dd id="trouble-allowed" class="font-semibold">
              {if @allowed?, do: "Allowed here before", else: "Not one it knows"}
            </dd>
          </div>
          <div class="flex items-baseline justify-between gap-mid">
            <dt class={quiet_class()}>Its saved sign-in</dt>
            <dd id="trouble-pass" class={["font-semibold", !@signed_in? && tone_class(:warn)]}>
              {cond do
                @signed_in? -> "Accepted"
                @pass? -> "Brought, not accepted"
                true -> "Missing"
              end}
            </dd>
          </div>
        </dl>
        <Flow.steps class="pt-mid">
          <Flow.step n={1} now={now(assigns)} title="This device is online">
            It loaded this page.
          </Flow.step>
          <Flow.step n={2} now={now(assigns)} title="It reaches your Loopyard">
            At {@host}.
          </Flow.step>
          <Flow.step n={3} now={now(assigns)} title="It's your Loopyard">
            <%= if @app do %>
              The app checked: it only opens a Loopyard whose key it knows. The key ends …{@key_tail}.
            <% else %>
              A browser can't check this by itself. On the computer Loopyard runs on,
              <strong class="font-semibold">Add a device</strong>
              shows its key; the Loopyard app checks it for you.
            <% end %>
          </Flow.step>
          <Flow.step n={4} now={now(assigns)} title="This device is allowed">
            {if @signed_in?, do: "It is.", else: "Not at this address. This is where it stops."}
          </Flow.step>
        </Flow.steps>
        <p class={["pt-mid text-meta", quiet_class()]}>
          Every sign-in, and every one refused, is in the sign-in log on the computer Loopyard runs on, in its folder under <span class="literal">logs/sign-in.log</span>.
        </p>
      </details>
    </Flow.page>
    """
  end

  # Said to the app, which looks for that way once, without keeping it as
  # how to reach this Loopyard, and comes back here: it already knows this
  # Loopyard's addresses and key, and uses any of them only where that key
  # answers.
  defp try_way(way),
    do: "loopyard://route?" <> URI.encode_query(%{"try" => way, "page" => "/welcome"})

  # Why, in a sentence, where what arrived says.
  defp why(%{app: true, allowed?: true, pass?: false}),
    do: "It was allowed here before, but arrived without its saved sign-in."

  defp why(%{app: true, pass?: true}),
    do: "The sign-in it saved wasn't accepted here."

  defp why(_assigns), do: ""

  # The app's other way to this Loopyard, if there is one to try.
  defp other(%{app: true, relayed?: true}), do: "direct"
  defp other(%{app: true, relay?: true}), do: "relay"
  defp other(_assigns), do: nil

  # The step it stops at. Reading this page proves the first two; in the
  # app, which refuses any other key before sending anything, the third.
  defp now(%{signed_in?: true}), do: 5
  defp now(%{app: true, secure?: true}), do: 4
  defp now(_assigns), do: 3
end
