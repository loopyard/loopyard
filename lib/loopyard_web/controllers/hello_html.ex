defmodule LoopyardWeb.HelloHTML do
  use LoopyardWeb, :html

  def ask(assigns) do
    ~H"""
    <main class="mx-auto flex min-h-dvh max-w-sm flex-col justify-center px-6">
      <Brand.mark class="h-8 w-8" />
      <h1 class="pt-6 text-title font-semibold">What should we call you?</h1>
      <.note class="pt-2">
        Others here see this name beside what you type and on the agent you are looking at.
      </.note>
      <form method="post" action={~p"/hello"} class="space-y-4 pt-6">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <.field label="Name">
          <.input
            name="name"
            value={@name}
            autocomplete="nickname"
            maxlength="40"
            required
            autofocus
          />
        </.field>
        <.button type="submit" kind={:primary}>Continue</.button>
      </form>
      <%!-- The same person on another device: one press, and no second spelling. --%>
      <form :if={@here != []} method="post" action={~p"/hello"} id="here" class="pt-8">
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
