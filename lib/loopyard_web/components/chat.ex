defmodule LoopyardWeb.Chat do
  @moduledoc """
  How each item of a conversation is drawn (see `Loopyard.Transcript` for the
  kinds). Screenshots are never hidden inside a collapsed row: an image is
  shown where it happened, full width, and opens at full size on a tap.
  """
  use LoopyardWeb, :html

  attr :id, :string, required: true
  attr :items, :any, required: true, doc: "a LiveView stream of items"
  attr :base, :string, required: true, doc: "the address everything here hangs off"
  attr :watching, :boolean, default: false, doc: "show, with nothing to press"
  attr :accounts, :list, default: []
  attr :open, :boolean, default: false, doc: "show what each tool was given and gave back"
  attr :link, :boolean, default: false, doc: "each message and command links to itself"
  slot :inner_block, doc: "what to say while there is nothing"

  @doc "A run of items, newest last, kept up to date in place."
  def items(assigns) do
    ~H"""
    <div id={@id} phx-update="stream" class="space-y-4">
      <p
        id={@id <> "-empty"}
        class="hidden text-body text-neutral-500 only:block dark:text-neutral-400"
      >
        {render_slot(@inner_block)}
      </p>
      <div :for={{dom_id, item} <- @items} id={dom_id}>
        <.item
          item={item}
          base={@base}
          watching={@watching}
          accounts={@accounts}
          open={@open}
          at={@link && "#{@base}/items/#{String.replace_prefix(dom_id, "i-", "")}"}
        />
      </div>
    </div>
    """
  end

  @doc "The id an item takes in the page."
  def dom_id(%{id: id}), do: "i-" <> String.replace(id, ~r/[^A-Za-z0-9_-]/, "-")

  attr :item, :map, required: true
  attr :base, :string, required: true
  attr :watching, :boolean, default: false
  attr :accounts, :list, default: []
  attr :open, :boolean, default: false
  attr :at, :any, default: nil, doc: "this item's own address, when it is to link to itself"

  def item(%{item: %{kind: :user}} = assigns) do
    ~H"""
    <div class="rounded-xl bg-brand-iris-wash px-4 py-3 dark:bg-brand-iris-wash-dark">
      <.here :if={@at} at={@at} what="message" class="float-right -mr-2 -mt-1 ml-2 h-8" />
      <p :if={@item[:by]} class="pb-1 text-meta font-semibold text-neutral-600 dark:text-neutral-300">
        {@item.by}
      </p>
      <p :if={@item.text != ""} class="whitespace-pre-wrap break-words text-body">{@item.text}</p>
      <.images images={@item.images} base={@base} />
    </div>
    """
  end

  def item(%{item: %{kind: :text}} = assigns) do
    ~H"""
    <div class={["markdown-body min-w-0 break-words", nested(@item)]}>
      {Loopyard.Markdown.to_html(@item.text)}
    </div>
    """
  end

  def item(%{item: %{kind: :thinking}} = assigns) do
    ~H"""
    <details class={["text-meta text-neutral-500 dark:text-neutral-400", nested(@item)]}>
      <summary class="focus-ring inline-flex min-h-11 cursor-pointer items-center">Thought</summary>
      <p class="whitespace-pre-wrap break-words pb-2">{@item.text}</p>
    </details>
    """
  end

  def item(%{item: %{kind: :tool}} = assigns) do
    ~H"""
    <div class={nested(@item)}>
      <details
        open={assigns[:open]}
        class="group rounded-lg bg-black/[.04] dark:bg-white/[.07]"
      >
        <summary class="focus-ring flex min-h-11 cursor-pointer list-none items-center gap-2 px-3 text-meta">
          <.tool_mark status={@item.status} />
          <span class="font-mono font-semibold">{tool_name(@item)}</span>
          <span class="min-w-0 flex-1 truncate text-neutral-500 dark:text-neutral-400">{tool_line(
            @item
          )}</span>
          <.here :if={assigns[:at]} at={@at} what="command" class="-mr-2 min-h-11" />
        </summary>
        <div class="space-y-2 px-3 pb-3">
          <pre class="max-h-64 overflow-auto whitespace-pre-wrap break-words font-mono text-meta">{tool_input(@item)}</pre>
          <pre
            :if={@item.output not in [nil, ""]}
            class="max-h-96 overflow-auto whitespace-pre-wrap break-words rounded bg-black/5 p-2 font-mono text-meta dark:bg-white/10"
          >{@item.output}</pre>
        </div>
      </details>
      <%!-- A sub-agent or a background command has a page of its own. --%>
      <.link
        :if={@item.task && @item.task[:shown] != false}
        navigate={"#{@base}/tasks/#{String.replace_prefix(@item.id, "t:", "")}"}
        class="focus-ring flex min-h-11 items-center gap-2 rounded-lg px-3 text-meta hover:bg-black/5 dark:hover:bg-white/10"
      >
        <span class="min-w-0 flex-1 truncate text-neutral-500 dark:text-neutral-400">
          {task_line(@item.task)}
        </span>
        <span class="flex-none text-brand-iris dark:text-brand-iris-bright">Open ›</span>
      </.link>
      <.images images={@item.images} base={@base} />
    </div>
    """
  end

  # Someone following along sees what is being asked, with nothing to press.
  def item(%{item: %{kind: kind, status: :open}, watching: true} = assigns)
      when kind in [:question, :permission] do
    ~H"""
    <div class="rounded-xl border-2 border-brand-flame/60 p-4">
      <p class="text-meta font-semibold uppercase tracking-wide text-brand-flame dark:text-brand-flame-bright">
        Waiting for its owner
      </p>
      <p :for={question <- @item[:questions] || []} class="pt-1 text-body">{question["question"]}</p>
      <p :if={@item.kind == :permission} class="pt-1 text-body">
        Claude wants to use {@item.tool}<span :if={@item.description}>: {@item.description}</span>
      </p>
    </div>
    """
  end

  def item(%{item: %{kind: :question, status: :open}} = assigns) do
    ~H"""
    <form
      phx-submit="answer_question"
      class="rounded-xl border-2 border-brand-flame/60 p-4"
      id={"form-" <> @item.request_id}
    >
      <input type="hidden" name="request_id" value={@item.request_id} />
      <fieldset :for={{question, index} <- Enum.with_index(@item.questions)} class="mt-8 first:mt-0">
        <input type="hidden" name={"text[#{index}]"} value={question["question"]} />
        <legend class="pb-2">
          <span
            :if={question["header"]}
            class="block text-meta font-semibold uppercase tracking-wide text-brand-flame dark:text-brand-flame-bright"
          >{question["header"]}</span>
          <span class="block text-body font-medium">{question["question"]}</span>
        </legend>
        <label
          :for={option <- List.wrap(question["options"])}
          class="flex min-h-11 cursor-pointer items-start gap-3 rounded-lg px-2 py-2 hover:bg-black/5 dark:hover:bg-white/10"
        >
          <input
            type={if question["multiSelect"], do: "checkbox", else: "radio"}
            name={"choice[#{index}][]"}
            value={option["label"]}
            class="mt-1 h-dot w-dot flex-none accent-brand-iris"
          />
          <span class="min-w-0">
            <span class="block text-body">{option["label"]}</span>
            <span
              :if={option["description"]}
              class="block text-meta text-neutral-500 dark:text-neutral-400"
            >{option["description"]}</span>
          </span>
        </label>
        <input
          type="text"
          name={"other[#{index}]"}
          placeholder="Or say something else"
          class={[input_class(), "mt-2"]}
          autocomplete="off"
        />
      </fieldset>
      <div class="pt-6"><.button type="submit" kind={:primary}>Send answer</.button></div>
    </form>
    """
  end

  def item(%{item: %{kind: :question}} = assigns) do
    ~H"""
    <div class="rounded-xl bg-black/[.04] px-4 py-3 dark:bg-white/[.07]">
      <p :for={question <- @item.questions} class="text-body">
        <span class="text-neutral-500 dark:text-neutral-400">{question["question"]}</span>
        <span class="font-medium">{@item.answers[question["question"]] || closed(@item.status)}</span>
      </p>
    </div>
    """
  end

  def item(%{item: %{kind: :permission}} = assigns) do
    ~H"""
    <div class={[
      "rounded-xl p-4",
      if(@item.status == :open,
        do: "border-2 border-brand-flame/60",
        else: "bg-black/[.04] dark:bg-white/[.07]"
      )
    ]}>
      <p class="text-body">
        <span class="font-medium">Claude wants to use {@item.tool}</span><span :if={@item.description}>: {@item.description}</span>
      </p>
      <pre class="mt-2 max-h-48 overflow-auto whitespace-pre-wrap break-words rounded bg-black/5 p-2 font-mono text-meta dark:bg-white/10">{tool_input(@item)}</pre>
      <div :if={@item.status == :open} class="flex gap-3 pt-3">
        <.button
          kind={:primary}
          phx-click="answer"
          phx-value-id={@item.request_id}
          phx-value-answer="allow"
        >Allow</.button>
        <.button phx-click="answer" phx-value-id={@item.request_id} phx-value-answer="deny">Deny</.button>
      </div>
      <p :if={@item.status != :open} class="pt-2 text-meta text-neutral-500 dark:text-neutral-400">
        {closed(@item.status)}
      </p>
    </div>
    """
  end

  def item(%{item: %{kind: :note}} = assigns) do
    ~H"""
    <div class={["text-meta", note_tone(@item.tone)]}>
      <p>{note_text(@item, @accounts)}</p>
      <p :if={@item.detail} class="whitespace-pre-wrap break-words pt-1 opacity-80">{@item.detail}</p>
    </div>
    """
  end

  def item(assigns), do: ~H""

  attr :images, :list, required: true
  attr :base, :string, required: true

  defp images(assigns) do
    ~H"""
    <a
      :for={image <- @images}
      href={"#{@base}/artifacts/#{image.sha}"}
      target="_blank"
      rel="noopener"
      class="focus-ring mt-2 block"
    >
      <img
        src={"#{@base}/artifacts/#{image.sha}"}
        alt="Image from the conversation"
        loading="lazy"
        class="max-h-[70vh] w-auto max-w-full rounded-lg border border-black/10 dark:border-white/10"
      />
    </a>
    """
  end

  attr :status, :atom, required: true

  defp tool_mark(%{status: :running} = assigns),
    do:
      ~H|<Brand.mark class="h-4 w-4 flex-none text-brand-iris dark:text-brand-iris-bright" animated />|

  defp tool_mark(%{status: :ok} = assigns),
    do:
      ~H|<span class="flex-none text-brand-moss dark:text-brand-moss-bright" aria-label="Done">✓</span>|

  defp tool_mark(%{status: :error} = assigns),
    do:
      ~H|<span class="flex-none text-brand-rose dark:text-brand-rose-bright" aria-label="Failed">✕</span>|

  defp tool_mark(assigns),
    do: ~H|<span class="flex-none text-neutral-400" aria-label="Interrupted">–</span>|

  # What a sub-agent did sits under the call that started it, set in.
  attr :at, :string, required: true
  attr :what, :string, required: true
  attr :class, :string, default: nil

  # Pressing it puts this item's address in the address bar, to copy and send.
  defp here(assigns) do
    ~H"""
    <.link
      patch={@at}
      aria-label={"Link to this " <> @what}
      title={"Link to this " <> @what}
      class={[
        "focus-ring tap-target inline-flex w-8 flex-none items-center justify-center text-meta",
        "text-neutral-400 hover:text-brand-iris dark:text-neutral-500 dark:hover:text-brand-iris-bright",
        @class
      ]}
    >
      #
    </.link>
    """
  end

  defp nested(%{parent: parent}) when is_binary(parent),
    do: "ml-3 border-l-2 border-brand-iris-soft/50 pl-3"

  defp nested(_), do: nil

  defp tool_name(%{name: "mcp__" <> rest}), do: rest |> String.split("__") |> List.last()
  defp tool_name(%{name: name}), do: name

  defp tool_line(%{input: %{"description" => text}}) when is_binary(text), do: text
  defp tool_line(%{input: %{"command" => text}}) when is_binary(text), do: text
  defp tool_line(%{input: %{"file_path" => path}}) when is_binary(path), do: short_folder(path)
  defp tool_line(%{input: %{"pattern" => text}}) when is_binary(text), do: text
  defp tool_line(%{input: %{"query" => text}}) when is_binary(text), do: text
  defp tool_line(%{input: %{"url" => text}}) when is_binary(text), do: text
  defp tool_line(%{input: %{"prompt" => text}}) when is_binary(text), do: text
  defp tool_line(_), do: nil

  defp tool_input(%{input: %{"command" => command}}) when is_binary(command), do: "$ " <> command

  defp tool_input(%{input: input}) do
    case Jason.encode(input, pretty: true) do
      {:ok, json} when byte_size(json) > 4_000 -> String.slice(json, 0, 4_000) <> "\n…"
      {:ok, json} -> json
      _ -> inspect(input)
    end
  end

  # What a sub-agent or a background command is doing. Once it is over, what
  # Claude was told about it says everything.
  defp task_line(%{summary: summary}) when is_binary(summary), do: summary

  defp task_line(task),
    do: "#{task_kind(task)}: #{task[:description]} · #{task |> task_words() |> elem(0)}"

  defp closed(:answered), do: "Answered."
  defp closed(:allowed), do: "Allowed."
  defp closed(:denied), do: "Denied."
  defp closed(_), do: "No longer waiting."

  defp note_tone(:error), do: "text-brand-rose dark:text-brand-rose-bright"
  defp note_tone(:ok), do: "text-brand-moss dark:text-brand-moss-bright"
  defp note_tone(_), do: "text-neutral-500 dark:text-neutral-400"

  defp note_text(%{account: id}, accounts) when is_binary(id),
    do: "Started on #{name(accounts, id)}."

  defp note_text(%{from: from, to: to}, accounts) when is_binary(to),
    do: "Moved from #{name(accounts, from)} to #{name(accounts, to)}."

  defp note_text(%{text: text}, _accounts), do: text

  defp name(accounts, id),
    do: Enum.find_value(accounts, "an account that was removed", &(&1.id == id && &1.name))
end
