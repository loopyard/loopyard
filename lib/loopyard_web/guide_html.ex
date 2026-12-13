defmodule LoopyardWeb.GuideHTML do
  @moduledoc """
  The page `LoopyardWeb.Guide` shows over plain http, before the browser's
  certificate warning: where the device is, what the next three screens
  will be and what to press on each, then the button on to the server.
  Rendered to a string; there is no script.
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [button_class: 1]
  import LoopyardWeb.UI.Look, only: [quiet_class: 0]
  alias LoopyardWeb.Flow

  @doc "The guide for an asking link: `url` is where it goes on to, `host` what the warning names."
  def page(assigns), do: assigns |> doc() |> html()

  @doc "The page for a code that is spent, run out, or not an asking one."
  def gone(assigns), do: assigns |> gone_doc() |> html()

  defp html(rendered),
    do: rendered |> Phoenix.HTML.Safe.to_iodata() |> IO.iodata_to_binary()

  defp doc(assigns) do
    ~H"""
    <.frame>
      <Flow.head title="Next, your browser warns you">
        <p>
          This device has found {@name}. Before it can sign in, the browser shows three warnings
          about {@name}'s certificate. On each, press what is outlined here.
        </p>
      </Flow.head>

      <div class="pt-major">
        <Flow.steps id="guide-warnings" aria-label="What your browser will show">
          <Flow.step n={1} title="Press Show Details">
            <.panel>
              <p class="text-body font-semibold text-white/60">This Connection Is Not Private</p>
              <p class="pt-minor text-meta text-white/45">
                This website may be impersonating “{@host}” to steal your personal or financial
                information. You should close this page.
              </p>
              <div class="flex justify-end gap-near pt-mid">
                <.press>Show Details</.press>
                <.idle>Close Page</.idle>
              </div>
            </.panel>
          </Flow.step>
          <Flow.step n={2} title="Press visit this website">
            <.panel>
              <p class="text-meta text-white/50">
                Safari warns you when a website has a certificate that is not valid. If you
                understand the risks involved, you can <.press link>visit this website</.press>.
              </p>
            </.panel>
          </Flow.step>
          <Flow.step n={3} title="Press Visit Website">
            <.panel>
              <p class="text-meta font-semibold text-white/60">
                Are you sure you want to visit this website on a connection that is not private?
              </p>
              <div class="flex gap-near pt-mid">
                <.idle>Cancel</.idle>
                <.press>Visit Website</.press>
              </div>
            </.panel>
          </Flow.step>
        </Flow.steps>
      </div>

      <p class={["pt-major text-body", quiet_class()]}>
        The warning is about your own Loopyard. {@name} made its own certificate, which no browser
        knows, so the browser cannot vouch for it. The connection is still encrypted.
      </p>

      <a
        id="guide-continue"
        href={@url}
        rel="noreferrer"
        class={[button_class(:primary), "mt-major w-full"]}
      >
        Continue to the warning
      </a>

      <p class={["pt-major text-body", quiet_class()]}>
        After the warnings this device shows six digits. The screen you scanned shows the same
        digits beside Allow: press it there, and this device signs in.
      </p>
      <div class="pt-major">
        <Flow.problem title="Stuck?" id="guide-stuck">
          <p>If the page stays as it was after Visit Website, reload it.</p>
          <p>
            Not Safari? Chrome says Advanced, then Proceed. Firefox says Advanced, then Accept the
            Risk and Continue.
          </p>
        </Flow.problem>
      </div>
    </.frame>
    """
  end

  defp gone_doc(assigns) do
    ~H"""
    <.frame>
      <Flow.head title="This code no longer works">
        <p>
          It was used already, or it is more than ten minutes old. Nothing is wrong with this
          device.
        </p>
        <p>
          On a device where you're signed in, open <strong>Add a device</strong> again and scan the
          new code it shows.
        </p>
      </Flow.head>
    </.frame>
    """
  end

  slot :inner_block, required: true

  defp frame(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="robots" content="noindex" />
        <title>Loopyard</title>
        <link rel="stylesheet" href="/assets/app.css" />
      </head>
      <body class="bg-brand-paper font-sans text-neutral-900 antialiased dark:bg-brand-ink dark:text-neutral-100">
        <Flow.page>{render_slot(@inner_block)}</Flow.page>
      </body>
    </html>
    """
  end

  slot :inner_block, required: true

  # One of the browser's screens, in its own greys whatever the theme.
  defp panel(assigns) do
    ~H"""
    <div class="mt-near rounded-lg bg-neutral-700 p-mid shadow-sm">
      {render_slot(@inner_block)}
    </div>
    """
  end

  slot :inner_block, required: true

  # A button of the browser's that is not the one to press.
  defp idle(assigns) do
    ~H"""
    <span class="inline-flex items-center justify-center rounded-md bg-white/10 px-mid py-minor text-meta text-white/40">
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :link, :boolean, default: false
  slot :inner_block, required: true

  # The thing to press: at full strength and outlined.
  defp press(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center justify-center rounded-md px-mid py-minor text-meta font-semibold text-white outline outline-2 outline-offset-2 outline-brand-iris-bright",
      if(@link, do: "underline", else: "bg-white/20")
    ]}>
      {render_slot(@inner_block)}
    </span>
    """
  end
end
