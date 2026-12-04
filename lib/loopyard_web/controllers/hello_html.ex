defmodule LoopyardWeb.HelloHTML do
  use LoopyardWeb, :html

  def ask(assigns) do
    ~H"""
    <main class="mx-auto flex min-h-dvh max-w-sm flex-col justify-center px-6">
      <Brand.mark class="h-8 w-8" />
      <h1 class="pt-6 text-title font-semibold">What should we call you?</h1>
      <p class="pt-2 text-body text-neutral-600 dark:text-neutral-300">
        Others here see this name beside what you type and on the agent you are looking at.
      </p>
      <form method="post" action={~p"/hello"} class="space-y-4 pt-6">
        <input type="hidden" name="_csrf_token" value={get_csrf_token()} />
        <.field label="Name">
          <input
            type="text"
            name="name"
            value={@name}
            class={input_class()}
            autocomplete="nickname"
            maxlength="40"
            required
            autofocus
          />
        </.field>
        <.button type="submit" kind={:primary}>Continue</.button>
      </form>
    </main>
    """
  end
end
