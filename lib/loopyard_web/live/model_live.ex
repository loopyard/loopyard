defmodule LoopyardWeb.ModelLive do
  @moduledoc """
  The toolbar's resources in a native popover. The chat underneath
  hears the same model, effort and account changes as the web picker.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents}
  alias LoopyardWeb.Models

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} ->
        if connected?(socket) do
          Agents.subscribe(id)
          Accounts.subscribe()
        end

        {:ok,
         socket
         |> assign(id: id, page_title: "Resources", accounts: Accounts.list(), choice_error: nil)
         |> load()}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  defp load(socket) do
    view = Agents.summary(socket.assigns.id)
    models = Models.available(view)
    {agent, effort_now} = Models.for_session(view)

    assign(socket,
      agent: agent,
      models: models,
      model_now: view.model_now,
      effort_now: effort_now,
      spent: view.spent,
      status: view.status
    )
  end

  @impl true
  def handle_event("model", %{"model" => model} = params, socket) do
    choose(socket, params["generation"], :model, model)
  end

  def handle_event("effort", %{"effort" => effort} = params, socket) do
    choose(socket, params["generation"], :effort, effort)
  end

  def handle_event("move", %{"to" => to, "mode" => "drain"}, socket) do
    case Agents.move(socket.assigns.id, to, :drain) do
      :ok ->
        {:noreply,
         socket
         |> assign(choice_error: nil)
         |> load()
         |> Hyperkit.Shell.close(~p"/agents/#{socket.assigns.id}")}

      {:error, why} ->
        {:noreply, assign(socket, choice_error: why)}
    end
  end

  defp choose(socket, generation, key, value) do
    error =
      case Agents.change_setting(socket.assigns.id, generation, key, value) do
        :ok -> nil
        {:error, message} -> message
      end

    {:noreply, socket |> assign(choice_error: error) |> load()}
  end

  @impl true
  def handle_info({:agent_view, _id}, socket), do: {:noreply, load(socket)}

  def handle_info({:accounts, _}, socket),
    do: {:noreply, assign(socket, accounts: Accounts.list())}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <.sheet id="model-sheet" title="Resources" present="popover" close={~p"/agents/#{@id}"}>
      <p :if={@choice_error} role="alert" class={["px-mid pb-minor text-body", tone_class(:bad)]}>
        {@choice_error}
      </p>
      <Models.model_picker
        agent={@agent}
        models={@models}
        model_now={@model_now}
        effort_now={@effort_now}
        accounts={@accounts}
        status={@status}
        spent={@spent}
      />
    </.sheet>
    """
  end
end
