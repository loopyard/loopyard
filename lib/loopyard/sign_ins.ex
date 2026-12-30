defmodule Loopyard.SignIns do
  @moduledoc """
  One sign-in for each account, the same on every machine.

  Claude's long-lived token, a key and a Google sign-in are only ever
  copied. A ChatGPT sign-in is renewed every few days, with a token that
  works once: were each machine to renew its own copy, all but one would
  stop working. So this process alone renews it (`Loopyard.Codex.Renewal`),
  days before it ends, keeps it, and gives every machine that runs agents
  on the account the new one, without what renews it
  (`LoopyardRunner.CodexSignIn`). A machine that was away gets it as it is
  back.

  It follows that a sign-in works everywhere or nowhere. When an agent
  cannot sign in (`failed/2`), the account is looked at, not the machine:
  renewed, or its provider asked. Working again, the agents it stopped go
  on by themselves; refused, the account is marked so
  (`Accounts.refuse/2`), every agent on it says it cannot sign in, and
  signing in once, on the account, brings them all back.
  """
  use GenServer
  require Logger

  use Loopyard.StateVersion,
    version: 1,
    keys: [:every, :accounts, :asking, :told]

  alias Loopyard.{Accounts, Agents, Machines}
  alias Loopyard.Codex.{Credentials, Renewal}

  # Renewed when it has less than this left: days in which OpenAI, or this
  # server, may be out of reach without an agent noticing.
  @ahead_s 2 * 86_400
  # A ChatGPT sign-in that does not say when it ends lasts about this long.
  @lasts_s 10 * 86_400
  @again_ms 30_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Agent `agent` could not sign in with `account`."
  def failed(account, agent), do: GenServer.cast(__MODULE__, {:failed, account, agent})

  @doc "A machine is here: it is given the sign-ins of the accounts its agents use."
  def attached(machine), do: GenServer.cast(__MODULE__, {:attached, machine})

  @doc "A machine has a sign-in it renewed itself, from when machines did."
  def offered(machine, kind, account, auth),
    do: GenServer.cast(__MODULE__, {:offered, machine, kind, account, auth})

  @doc "Renew what is due now, as it does every hour."
  def look, do: GenServer.cast(__MODULE__, :look)

  @impl true
  def init(opts) do
    Accounts.subscribe()

    every =
      Keyword.get(opts, :every_ms, Application.get_env(:loopyard, :sign_ins_every_ms, 3_600_000))

    # The first a little after the start, when its machines are back.
    if every, do: Process.send_after(self(), :tick, min(every, 120_000))

    {:ok,
     %{
       every: every,
       accounts: marks(),
       # Accounts being renewed or asked about: task ref => id.
       asking: %{},
       # The agents that could not sign in and are to try again, once each in
       # a while: account => %{agent => when}.
       told: %{}
     }}
  end

  @impl true
  def handle_cast({:failed, id, agent}, state), do: {:noreply, look_at(state, id, agent)}

  def handle_cast(:look, state), do: {:noreply, renew_due(state)}

  def handle_cast({:attached, machine}, state) do
    for %{kind: "codex", id: id} <- Accounts.list(),
        do: give(machine, id, if(machine in users(id), do: for_machine(id)))

    {:noreply, state}
  end

  # Only where the server's own no longer works: a machine must not be able
  # to put another in the place of one that does, for every machine.
  def handle_cast({:offered, machine, "codex", id, auth}, state) do
    with %{kind: "codex"} = account <- Accounts.get(id),
         true <- spent?(account),
         true <-
           Enum.any?(
             Agents.list() ++ Agents.archived(),
             &(&1.account_id == id and &1.machine_id == machine)
           ),
         {:ok, ours} <- Accounts.token(id),
         true <- Credentials.newer?(auth, ours),
         {:ok, credential, _} <- Credentials.parse(auth) do
      Logger.info("sign-ins: took the newer sign-in of account #{id} from machine #{machine}")
      {:noreply, renewed(state, id, credential)}
    else
      _ ->
        # Not one to keep: the machine has the server's, or none.
        give(machine, id, if(machine in users(id), do: for_machine(id), else: :forget))
        {:noreply, state}
    end
  end

  def handle_cast({:offered, _machine, _kind, _id, _auth}, state), do: {:noreply, state}

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, state.every)
    {:noreply, renew_due(state)}
  end

  def handle_info({:look_again, id, agent}, state), do: {:noreply, look_at(state, id, agent)}

  # What an account's sign-in is may have changed, by whoever changed it.
  def handle_info({:accounts, :changed}, state) do
    now = marks()

    for {id, _} <- state.accounts,
        not is_map_key(now, id),
        machine <- attached_machines(),
        do: give(machine, id, :forget)

    changed = for {id, mark} <- now, state.accounts[id] not in [nil, mark], do: id

    for id <- changed do
      if elem(now[id], 1) != elem(state.accounts[id], 1), do: give_all(id)
      Agents.sign_in_changed(id)
    end

    {:noreply, %{state | accounts: now, told: Map.drop(state.told, changed)}}
  end

  def handle_info({ref, result}, %{asking: asking} = state) when is_map_key(asking, ref) do
    Process.demonitor(ref, [:flush])
    {id, asking} = Map.pop(asking, ref)
    {:noreply, answered(%{state | asking: asking}, id, result)}
  end

  def handle_info({:DOWN, ref, :process, _, _}, %{asking: asking} = state)
      when is_map_key(asking, ref) do
    # It ended without an answer, which says nothing of the sign-in: the
    # agents that wait on it may ask again.
    {id, asking} = Map.pop(asking, ref)
    Logger.warning("sign-ins: account #{id}: the renewal ended without an answer")
    {:noreply, %{state | asking: asking, told: Map.delete(state.told, id)}}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # A crash report must not hold a sign-in a machine offered.
  @impl true
  def format_status(status), do: Loopyard.Inference.SignInCLI.redact(status)

  # --- an agent could not sign in ---

  defp look_at(state, id, agent) do
    account = Accounts.get(id)
    told = told(state, id)

    cond do
      account == nil or Accounts.refused?(account) or id in Map.values(state.asking) ->
        # Said already, or about to be.
        state

      # Tried again on what the account has now, and still it could not.
      agent in told ->
        refuse(state, id)

      chatgpt(id) != nil and not all_follow?(id) ->
        Process.send_after(self(), {:look_again, id, agent}, @again_ms)
        state

      # Renewed just now, and this agent had begun with the one before.
      chatgpt(id) != nil and just_renewed?(id) ->
        Agents.sign_in_changed(id, agent)
        tell(state, id, agent)

      chatgpt(id) != nil ->
        ask(tell(state, id, agent), id, &renew/1)

      Accounts.checkable?(account) and Application.get_env(:loopyard, :check_accounts, true) ->
        ask(tell(state, id, agent), id, &check/1)

      true ->
        refuse(state, id)
    end
  end

  defp told(state, id) do
    for {agent, at} <- state.told[id] || %{}, now() - at < 900, do: agent
  end

  defp tell(state, id, agent),
    do: %{state | told: Map.update(state.told, id, %{agent => now()}, &Map.put(&1, agent, now()))}

  defp refuse(state, id) do
    account = Accounts.get(id)
    Accounts.refuse(id, "#{Accounts.maker(account)} no longer accepts this sign-in.")
    state
  end

  defp ask(state, id, fun) do
    task = Task.Supervisor.async_nolink(Loopyard.Harnesses.Tasks, fn -> fun.(id) end)
    put_in(state.asking[task.ref], id)
  end

  defp renew(id) do
    with {:ok, credential} <- Accounts.token(id), do: Renewal.renew(id, credential)
  end

  defp check(id) do
    Accounts.check(id)
    if match?(%{check: %{"ok" => true}}, Accounts.get(id)), do: :works, else: :asked
  end

  # --- what came of it ---

  defp answered(state, id, {:ok, credential}), do: renewed(state, id, credential)

  defp answered(state, id, :refused) do
    Renewal.done(id)

    case chatgpt(id) do
      # Signed in again meanwhile: this was about the one before.
      %{} = sign_in ->
        if just_renewed?(id) do
          state
        else
          # What agents hold works until it ends, unless one just failed.
          if told(state, id) == [] and ends(sign_in) > now(),
            do:
              Accounts.ending(
                id,
                "OpenAI ended this sign-in. Agents on it stop #{day(ends(sign_in))} unless you sign in again."
              ),
            else: refuse(state, id)

          state
        end

      nil ->
        state
    end
  end

  # The provider takes it: the agent's own failure was something else, and
  # it tries once more.
  defp answered(state, id, :works) do
    for agent <- told(state, id), do: Agents.sign_in_changed(id, agent)
    state
  end

  # Refused is on the account by now (`Accounts.check/1`).
  defp answered(state, _id, :asked), do: state

  defp answered(state, id, {:error, why}) do
    Logger.warning("sign-ins: account #{id}: #{why}")
    # Not known to be bad: asked again at the next hour, or the next failure.
    %{state | told: Map.delete(state.told, id)}
  end

  defp answered(state, _id, _gone), do: state

  # Kept first, then given to every machine, then the agents it stopped.
  defp renewed(state, id, credential) do
    with {:ok, ours} <- Accounts.token(id),
         true <- Credentials.newer?(credential, ours) or Credentials.replaces?(credential, ours) do
      Accounts.renewed(id, credential)
      Renewal.done(id)
      give_all(id)
      Agents.sign_in_changed(id)
    else
      # Kept already, or the account was removed meanwhile.
      _ -> Renewal.done(id)
    end

    state
  end

  defp renew_due(state) do
    due =
      for %{kind: "codex", id: id} = account <- Accounts.list(),
          not Accounts.refused?(account),
          id not in Map.values(state.asking),
          %{} = sign_in <- [chatgpt(id)],
          ends(sign_in) - now() < @ahead_s,
          do: {id, account, ends(sign_in) <= now()}

    Enum.reduce(due, state, fn {id, account, ended?}, state ->
      cond do
        not all_follow?(id) ->
          Logger.warning(
            "sign-ins: account #{id} is due, and waits for a machine whose Loopyard is out of date"
          )

          state

        # A machine that is away may hold the one that still renews.
        ended? and Enum.any?(users(id), &(&1 not in attached_machines())) ->
          state

        Accounts.ending?(account) and not ended? ->
          state

        true ->
          ask(state, id, &renew/1)
      end
    end)
  end

  # --- the machines ---

  defp give_all(id) do
    if match?(%{kind: "codex"}, Accounts.get(id)),
      do: for(machine <- users(id), do: give(machine, id, for_machine(id)))
  end

  defp give(machine, id, auth) do
    if follows?(machine), do: Machines.send_to(machine, {:sign_in, "codex", id, auth})
    :ok
  end

  defp for_machine(id) do
    case Accounts.token(id) do
      {:ok, credential} -> Credentials.for_machine(credential)
      _ -> nil
    end
  end

  # The machines with an agent on the account.
  defp users(id), do: for(%{account_id: ^id, machine_id: m} <- Agents.list(), uniq: true, do: m)

  defp attached_machines,
    do: for(%{attached: true, machine: %{id: id}} <- Machines.list(), do: id)

  # One from before does not know the message.
  defp follows?(machine), do: get_in(Machines.facts(machine), ["acp", "sign_ins"]) == true

  # Until every machine here takes what is renewed, none is.
  defp all_follow?(id), do: Enum.all?(users(id), &(&1 not in attached_machines() or follows?(&1)))

  # --- the sign-in ---

  defp chatgpt(id) do
    with %{kind: "codex"} <- Accounts.get(id), {:ok, credential} <- Accounts.token(id) do
      Credentials.sign_in(credential)
    else
      _ -> nil
    end
  end

  defp spent?(account) do
    Accounts.refused?(account) or Accounts.ending?(account) or
      case chatgpt(account.id) do
        nil -> false
        sign_in -> ends(sign_in) <= now()
      end
  end

  defp ends(%{ends: at}) when is_integer(at), do: at
  defp ends(sign_in), do: renewed_at(sign_in) + @lasts_s

  defp just_renewed?(id), do: now() - renewed_at(chatgpt(id)) < 600

  defp renewed_at(%{renewed: at}) when is_binary(at) do
    case DateTime.from_iso8601(at) do
      {:ok, at, _} -> DateTime.to_unix(at)
      _ -> 0
    end
  end

  defp renewed_at(_), do: 0

  defp day(unix), do: unix |> DateTime.from_unix!() |> Calendar.strftime("%B %-d")
  defp now, do: System.os_time(:second)

  # What matters here of each account: whether it is refused, and which
  # sign-in it has.
  defp marks, do: Map.new(Accounts.list(), &{&1.id, {Accounts.refused?(&1), &1.signed_at}})
end
