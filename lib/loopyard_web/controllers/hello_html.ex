defmodule LoopyardWeb.HelloHTML do
  use LoopyardWeb, :html

  def ask(assigns) do
    ~H"""
    <main
      class={
        [
          "mx-auto flex max-w-sm flex-col px-6",
          # A change starts at the top of the app's sheet; on a wide page
          # of its own it sits in the middle, as the first asking does.
          if(@changing, do: "py-6 md:min-h-dvh md:justify-center", else: "min-h-dvh justify-center")
        ]
      }
      data-shell-present={@changing && "sheet"}
    >
      <Brand.mark :if={!@changing} class="h-8 w-8" />
      <%!-- Changing it in the app, the sheet's bar already says "Your name". --%>
      <h1
        class={["text-title font-semibold", !@changing && "pt-6"]}
        data-shell-chrome={@changing && "title"}
      >
        {if @changing, do: "Your name", else: "What should we call you?"}
      </h1>
      <.note class="pt-2">
        Others here see this name beside what you type and on the agent you are looking at.
      </.note>
      <form method="post" action={~p"/hello"} class="space-y-4 pt-6">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <input :if={@from} type="hidden" name="from" value={@from} />
        <.field label="Name">
          <.input
            name="name"
            value={@name}
            autocomplete="nickname"
            maxlength="40"
            required
            autofocus={!@saved}
          />
        </.field>
        <div class="flex items-center gap-3">
          <.button type="submit" kind={:primary}>{if @changing, do: "Save", else: "Continue"}</.button>
          <%!-- The way out of a change, back to the page this was opened
          from. The native app has its own (the sheet's close), so there it
          is not drawn (`data-shell-chrome`). --%>
          <a
            :if={@changing}
            href={@from || ~p"/"}
            data-shell="dismiss"
            data-shell-chrome="back"
            class={button_class(:plain)}
          >
            Done
          </a>
          <.note :if={@saved} role="status">Saved.</.note>
        </div>
      </form>
      <%!-- The same person on another device: one press, and no second
      spelling. Not just after a change: the pages still loading again under
      the old name would be offered as someone else. --%>
      <form :if={@here != [] and not @saved} method="post" action={~p"/hello"} id="here" class="pt-8">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <.note>Already here on another device? That's you:</.note>
        <div class="flex flex-wrap gap-2 pt-3">
          <.button :for={name <- @here} type="submit" name="name" value={name}>{name}</.button>
        </div>
      </form>
    </main>
    """
  end
end
