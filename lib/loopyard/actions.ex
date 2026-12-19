defmodule Loopyard.Actions do
  @moduledoc """
  What an agent may ask to change about itself, and what it may ask the
  person to allow, through its Loopyard tools (`list_actions`, `do_action`,
  `confirm`; `LoopyardRunner.MCP`). The same changes the agent's settings
  column makes, so a person and an agent change an agent one way.

  A proposal is shown to the person in the message box's place and the agent
  waits until they answer (`Loopyard.Agents.Server`). A routine one (a
  setting; a `confirm` its agent marked routine) is made at once where the
  agent's settings say so (`auto_approve`); anything else always waits.

  Adding an action: a clause of `plan/3` and of `describe/2`.
  """

  alias Loopyard.Accounts

  @actions ~w(rename group model effort account restart)

  @doc "The names `do_action` takes."
  def names, do: @actions

  @doc """
  What `list_actions` answers: each action, its value now and what it may
  become, for the agent's own Claude to read. `models` is what Claude said it
  offers (empty before it has said).
  """
  def describe(agent, models) do
    efforts = efforts(agent)
    account = Accounts.get(agent.account_id)

    others =
      for a <- Accounts.list(), a.id != agent.account_id, do: a.name

    [
      "Actions on this agent (do_action with action and value; the person approves each):",
      "- rename: its name, now #{inspect(agent.name)}.",
      "- group: the group it is listed under, now #{inspect(agent.group || "")} " <>
        "(empty for none).",
      "- model: now #{inspect(agent.model || "the default")}" <>
        if(models == [],
          do: ".",
          else: "; one of " <> Enum.map_join(models, ", ", &inspect(&1.value)) <> "."
        ),
      if(efforts != [],
        do:
          "- effort: now #{inspect(agent.effort || "the default")}; one of " <>
            Enum.map_join(efforts, ", ", &inspect/1) <> "."
      ),
      "- account: the account it runs on, now #{inspect(account && account.name)}" <>
        if(others == [],
          do: " (there is no other).",
          else: "; may move to " <> Enum.map_join(others, ", ", &inspect/1) <> "."
        ),
      "- restart: use value now to restart only this agent and resume its work. Always needs approval. Give the reason in why.",
      "For something outside Loopyard (a deploy, a push), use confirm instead."
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  @doc """
  A request from the agent's tools made into a proposal for the person:
  `{:ok, proposal}` or `{:error, words for Claude}`. A proposal is

      %{title: "Rename this agent", rows: [{"Name", "Bugs", "Design"}],
        why: nil | text, routine: boolean, change: term | nil}

  where `change` is what `Agents.Server` does once it is approved (nil for a
  `confirm`, which changes nothing here: the agent does the thing).
  """
  def plan(agent, %{"kind" => "message"} = request, _models),
    do: Loopyard.Inference.AgentMessages.plan(agent, request)

  def plan(agent, %{"kind" => "do", "action" => "restart"} = request, _models) do
    if request["value"] == "now" do
      notice =
        "This ends the current turn and may interrupt running tasks. Your conversation and settings stay saved. Loopyard will start this agent again and ask it to continue."

      why = Enum.join(Enum.reject([notice, blank(request["why"])], &is_nil/1), " ")

      {:ok,
       %{title: "Restart #{agent.name}?", rows: [], why: why, routine: false, change: :restart}}
    else
      {:error, "Use restart with value now to restart this agent."}
    end
  end

  def plan(agent, %{"kind" => "do", "action" => action} = request, models) do
    value = String.trim(request["value"] || "")

    with {:ok, proposal} <- plan_do(action, value, agent, models) do
      {:ok, Map.merge(proposal, %{why: blank(request["why"]), routine: true})}
    end
  end

  def plan(_agent, %{"kind" => "confirm", "what" => what} = request, _models)
      when is_binary(what) do
    case String.trim(what) do
      "" ->
        {:error, "Say what you will do, in `what`."}

      what ->
        {:ok,
         %{
           title: what,
           rows: [],
           why: blank(request["why"]),
           routine: request["routine"] == true,
           change: nil
         }}
    end
  end

  def plan(_agent, _request, _models),
    do: {:error, "That is not something Loopyard's tools can ask for."}

  defp plan_do("rename", value, agent, _models) do
    cond do
      value == "" ->
        {:error, "A name cannot be empty."}

      String.length(value) > 60 ->
        {:error, "A name is at most 60 characters."}

      value == agent.name ->
        {:error, "It is already called #{inspect(value)}."}

      true ->
        {:ok,
         change(
           "Rename this agent",
           "Name",
           agent.name,
           value,
           {:update, %{name: value, group: agent.group}}
         )}
    end
  end

  defp plan_do("group", value, agent, _models) do
    group = if value == "", do: nil, else: value

    if group == agent.group,
      do: {:error, "It is already in that group."},
      else:
        {:ok,
         change(
           "Change this agent's group",
           "Group",
           agent.group || "None",
           group || "None",
           {:update, %{name: agent.name, group: group}}
         )}
  end

  defp plan_do("model", value, agent, models) do
    known = Enum.map(models, & &1.value)

    cond do
      value == "" ->
        {:error, "Name a model; list_actions lists them."}

      known != [] and value not in known ->
        {:error, "#{inspect(value)} is not a model here; one of #{Enum.join(known, ", ")}."}

      value == agent.model ->
        {:error, "It already uses #{inspect(value)}."}

      true ->
        {:ok,
         change(
           "Change this agent's model",
           "Model",
           agent.model || "Default",
           name_of(value, models),
           {:model, value}
         )}
    end
  end

  defp plan_do("effort", value, agent, _models) do
    cond do
      efforts(agent) == [] ->
        {:error, "This model does not offer effort settings."}

      value not in efforts(agent) ->
        {:error, "Effort is one of #{Enum.join(efforts(agent), ", ")}."}

      value == agent.effort ->
        {:error, "Its effort is already #{value}."}

      true ->
        {:ok,
         change(
           "Change this agent's effort",
           "Effort",
           agent.effort || "Default",
           value,
           {:effort, value}
         )}
    end
  end

  defp plan_do("account", value, agent, _models) do
    case Enum.find(Accounts.list(), &(&1.name == value or &1.id == value)) do
      nil ->
        {:error, "There is no account called #{inspect(value)}; list_actions lists them."}

      %{id: id} when id == agent.account_id ->
        {:error, "It already runs on that account."}

      to ->
        from = Accounts.get(agent.account_id)

        {:ok,
         change(
           "Move this agent to another account",
           "Account",
           (from && from.name) || "None",
           to.name,
           {:move, to.id}
         )}
    end
  end

  defp plan_do(action, _value, _agent, _models),
    do: {:error, "There is no action #{inspect(action)}; one of #{Enum.join(@actions, ", ")}."}

  defp change(title, label, from, to, change),
    do: %{title: title, rows: [{label, from, to}], change: change}

  defp efforts(%{inference: session}), do: session.efforts

  defp efforts(agent),
    do:
      agent.account_id
      |> Accounts.get()
      |> Loopyard.Inference.Providers.for_account()
      |> Loopyard.Inference.Session.launch_efforts(agent.model)

  defp name_of(value, models) do
    case Enum.find(models, &(&1.value == value)) do
      %{name: name} when is_binary(name) -> name
      _ -> value
    end
  end

  defp blank(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  defp blank(_), do: nil

  @doc "What the agent is told once the person has answered."
  def told(%{change: nil, title: title}, true), do: "Approved: #{title}. Go ahead."

  def told(%{change: nil, title: title}, false),
    do: "Declined: #{title}. Do not do it; ask the person what they would like instead."

  def told(%{change: :restart}, true), do: "Restart approved. Loopyard will resume this agent."

  def told(%{rows: rows}, true),
    do:
      "Done: " <>
        Enum.map_join(rows, "; ", fn {label, from, to} -> "#{label} #{from} → #{to}" end) <> "."

  def told(%{title: title}, false), do: "The person declined: #{title}. Nothing was changed."
end
