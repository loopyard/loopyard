defmodule Loopyard.Account do
  @moduledoc """
  A subscription an agent runs on: Claude's (`kind` nil or "claude") or
  OpenAI's Codex ("codex"). The record holds what can be shown; the
  credential is in a separate owner-only file and is read only at the
  moment a process starts.
  """
  @derive Jason.Encoder
  # `login` is the owner's own note of which Claude login this is (Claude does
  # not say whose a long-lived token is); `signed_at` is when its token came.
  # `check` is how Claude last answered a test of the token:
  # `%{"ok" => bool, "at" => ms, "error" => text}`.
  # `kind` says which agent it runs: nil is Claude, as every account was
  # before there were others.
  # `models_out` is the models Claude refused at a limit of their own on this
  # account ("You've hit your Fable limit"), by family: `%{"fable" => resets
  # ms}`. Claude reports no window for them otherwise.
  defstruct [
    :id,
    :name,
    :kind,
    :created_at,
    :limits,
    :limits_at,
    :login,
    :signed_at,
    :check,
    :models_out
  ]
end

defmodule Loopyard.Accounts do
  @moduledoc """
  The accounts Loopyard can run agents on: Claude subscriptions from
  Anthropic, Codex from OpenAI.

  An account is added once, with the long-lived token `claude setup-token`
  prints for it. From then on no machine is signed in to Claude: the token is
  handed to a runner for each process and set in that process's environment
  only. It is never logged, never put in a transcript and never rendered.
  """

  alias Loopyard.{Account, Store}

  @topic "accounts"

  def subscribe, do: Loopyard.subscribe(@topic)
  def list, do: Store.all(Account)
  def get(id), do: Store.get(Account, id)

  alias Loopyard.Inference.{Providers, Credentials}

  def add(name, token), do: connect("claude", name, token)
  def add_codex(name, token), do: connect("codex", name, token)

  def connect(kind, name, text) when is_binary(name) and is_binary(text) do
    adapter = Providers.fetch(kind)

    with {:ok, credential, login} <- adapter.credentials.parse(text) do
      name = String.trim(name)

      account =
        create(
          if(name == "", do: free_name(adapter.name), else: name),
          credential,
          adapter.account
        )

      if login, do: note(account.id, login), else: {:ok, account}
    end
  end

  defp free_name(base) do
    taken = MapSet.new(list(), & &1.name)

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(&if(&1 == 1, do: base, else: "#{base} #{&1}"))
    |> Enum.find(&(&1 not in taken))
  end

  def renew(id, text), do: reconnect("claude", id, text)
  def renew_codex(id, text), do: reconnect("codex", id, text)

  def reconnect(kind, id, text) when is_binary(text) do
    with %Account{} = account <- get(id),
         ^kind <- Providers.kind(account),
         {:ok, credential, _} <- provider(account).credentials.parse(text) do
      Loopyard.write_private!(token_file(id), credential)
      change(id, &%{&1 | signed_at: Loopyard.now(), check: nil})
    else
      _ -> :error
    end
  end

  @doc "The account's own sign-in, renewed (`Loopyard.SignIns`)."
  def renewed(id, credential) do
    with %Account{} <- get(id) do
      Loopyard.write_private!(token_file(id), credential)
      change(id, &%{&1 | check: nil})
    end

    :ok
  end

  @doc "Its provider no longer takes the account's sign-in: no agent on it can run."
  def refuse(id, text), do: checked(id, %{"ok" => false, "error" => text})

  @doc "Its sign-in cannot be renewed, and works until it ends."
  def ending(id, text), do: checked(id, %{"ok" => nil, "ending" => true, "error" => text})

  def ending?(%Account{check: %{"ending" => true}}), do: true
  def ending?(_), do: false

  @doc "An agent was answered on the account, so its sign-in works, whatever was said of it."
  def works(id) do
    with %Account{} = account <- get(id),
         true <- refused?(account),
         do: change(id, &%{&1 | check: nil})

    :ok
  end

  defp checked(id, check) do
    change(id, &%{&1 | check: Map.put(check, "at", Loopyard.now())})
    :ok
  end

  def priced?(account), do: provider(account).pricing not in [nil, :tokens]
  def checkable?(account), do: Credentials.checkable?(provider(account).credentials)

  @doc "Whether an account runs Codex rather than Claude."
  def codex?(%Account{kind: "codex"}), do: true
  def codex?(_), do: false

  @doc """
  The providers an account can come from, in the order they are offered:
  `{kind, agent, maker}`. The kind is the account's own (nil for Claude).
  """
  def providers, do: Loopyard.Inference.Providers.choices()

  @doc "The coding agent an account runs: \"Claude\" or \"Codex\"."
  def agent_name(account), do: provider(account).name

  @doc "Who makes it, and so whose sign-in it is: \"Anthropic\" or \"OpenAI\"."
  def maker(account), do: provider(account).maker

  defp provider(account), do: Loopyard.Inference.Providers.for_account(account)

  # An account as it stands now, changed: two changes at once keep both.
  defp change(id, fun) do
    case Store.update(Account, id, fun) do
      %Account{} = account -> {:ok, changed(account)}
      nil -> :error
    end
  end

  defp create(name, token, kind) do
    now = Loopyard.now()

    account = %Account{
      id: Loopyard.new_id(),
      name: name,
      kind: kind,
      created_at: now,
      signed_at: now
    }

    Loopyard.write_private!(token_file(account.id), token)
    changed(Store.put(account))
  end

  def rename(id, name) do
    case String.trim(name) do
      "" -> :error
      name -> change(id, &%{&1 | name: name})
    end
  end

  @doc "Note which Claude login an account is, for the owner to tell them apart."
  def note(id, login) when is_binary(login) do
    login = login |> String.trim() |> String.slice(0, 120)
    change(id, &%{&1 | login: if(login == "", do: nil, else: login)})
  end

  @doc "Remove an account and its token."
  def remove(id) do
    File.rm(token_file(id))
    Store.delete(Account, id)
    Loopyard.broadcast(@topic, {:accounts, :changed})
    :ok
  end

  @doc "Whether the destination of a move has a plausible, non-refused sign-in."
  def signed_in?(%Account{} = account) do
    with false <- refused?(account),
         {:ok, credential} <- token(account.id) do
      match?({:ok, _, _}, provider(account).credentials.parse(credential))
    else
      _ -> false
    end
  end

  def signed_in?(nil), do: false

  @doc "The token for an account, for the environment of a process about to start."
  def token(id) do
    with true <- Loopyard.id?(id),
         {:ok, token} <- File.read(token_file(id)),
         token when token != "" <- String.trim(token) do
      {:ok, token}
    else
      _ -> :error
    end
  end

  @doc """
  Record that Claude refused a model at a limit of its own on this account
  (`family`, e.g. "fable"), until `resets` (ms).
  """
  def model_out(id, family, resets) when is_binary(family) and is_integer(resets) do
    case get(id) do
      %Account{} = account ->
        out = Map.put(account.models_out || %{}, family, resets)

        if out != account.models_out,
          do: change(id, &%{&1 | models_out: Map.put(&1.models_out || %{}, family, resets)})

        :ok

      nil ->
        :ok
    end
  end

  def model_out(_id, _family, _resets), do: :ok

  @doc """
  When a model named `name` ("Fable 5.2") is back on the account, in ms, if
  Claude has refused it at its own limit and the limit has not reset.
  """
  def model_back(%Account{models_out: %{} = out}, name) when is_binary(name) do
    family = name |> String.split(" ") |> hd() |> String.downcase()

    case out[family] do
      at when is_integer(at) -> if at > Loopyard.now(), do: at
      _ -> nil
    end
  end

  def model_back(_account, _name), do: nil

  @doc "Record what Claude last said about an account's limits (a `rate_limit_info`)."
  def observe(id, %{} = info) do
    case get(id) do
      %Account{limits: ^info} ->
        :ok

      %Account{} ->
        change(id, &%{&1 | limits: info, limits_at: Loopyard.now()})
        :ok

      nil ->
        :ok
    end
  end

  @doc "Run the provider's optional check and record its limits."
  def check(id) do
    with %Account{} = account <- get(id),
         true <- checkable?(account) do
      adapter = provider(account).credentials

      {result, info} =
        with {:ok, token} <- token(id),
             {:ok, credential, _} <- adapter.parse(token) do
          Credentials.check(adapter, credential)
        else
          _ -> {{:refused, "It has no working sign-in. Sign in again."}, nil}
        end

      check =
        case result do
          :ok -> %{"ok" => true, "at" => Loopyard.now()}
          :untested -> nil
          {:refused, text} -> %{"ok" => false, "at" => Loopyard.now(), "error" => text}
          {:error, text} -> %{"ok" => nil, "at" => Loopyard.now(), "error" => text}
        end

      # Asked over the network, which takes a while: only what was learned is
      # changed, and nothing when it was signed in again meanwhile.
      change(id, fn
        %{signed_at: at} = now when at == account.signed_at ->
          now = if info, do: %{now | limits: info, limits_at: Loopyard.now()}, else: now
          %{now | check: check}

        now ->
          now
      end)

      if check == nil or check["ok"], do: :ok, else: {:error, check["error"]}
    else
      false -> :ok
      nil -> {:error, "No such account."}
    end
  end

  @doc """
  Check the account in the background (`check/1`), unless it was checked in
  the last few minutes; `force` checks it regardless, as after a sign-in.
  """
  @recheck_ms 5 * 60_000

  def check_soon(id, force \\ false) do
    case Application.get_env(:loopyard, :check_accounts, true) && get(id) do
      %Account{check: %{"at" => at}} when not force and is_integer(at) ->
        if Loopyard.now() - at > @recheck_ms, do: Task.start(fn -> check(id) end)

      %Account{} ->
        Task.start(fn -> check(id) end)

      _none ->
        :ok
    end

    :ok
  end

  @doc "Whether Claude refused the account's token when last asked."
  def refused?(%Account{check: %{"ok" => false}}), do: true
  def refused?(_), do: false

  def out?(%Account{limits: %{"status" => "rejected"} = info}), do: not reset_passed?(info)
  def out?(_), do: false

  @doc """
  Whether an account whose plan is used up may still run, on usage credit
  (billed past the plan): Claude says the plan's window is spent and that
  credit is allowed. Such an account is not stopped, only paying differently.
  """
  def credit?(%Account{limits: %{"status" => "rejected", "overageStatus" => "allowed"}} = a),
    do: out?(a)

  def credit?(_), do: false

  defp reset_passed?(%{"resetsAt" => at}) when is_integer(at), do: at * 1000 < Loopyard.now()
  defp reset_passed?(_), do: false

  @doc """
  The limit windows Claude reported, fullest first:
  `[%{name: "seven_day", used: 0.74, resets_at: unix_seconds}]`.
  """
  def windows(%Account{limits: %{"unifiedWindows" => %{} = windows}}) do
    windows
    |> Enum.map(fn {name, w} ->
      %{name: name, used: w["utilization"], resets_at: w["resetsAt"], status: w["status"]}
    end)
    |> Enum.filter(&is_number(&1.used))
    # Usage credit is spent only past the plan: nothing to say until some is.
    |> Enum.reject(&(&1.name == "seven_day_overage_included" and &1.used <= 0))
    |> Enum.sort_by(& &1.used, :desc)
  end

  def windows(_), do: []

  # --- tokens Loopyard 1 already holds ---

  @doc "Names of Loopyard 1 sign-ins on this machine whose token could be imported."
  def importable do
    for dir <- v1_dirs(), {:ok, _token} <- [v1_token(dir)], do: Path.basename(dir)
  end

  @doc "Add the account Loopyard 1 holds under `name`."
  def import_v1(name) do
    with dir when is_binary(dir) <- Enum.find(v1_dirs(), &(Path.basename(&1) == name)),
         {:ok, token} <- v1_token(dir) do
      add(name, token)
    else
      _ -> {:error, "Nothing to import under that name."}
    end
  end

  defp v1_dirs do
    root = Application.get_env(:loopyard, :v1_home, Path.expand("~/.loopyard"))
    Path.wildcard(Path.join([root, "workstations", "*"]))
  end

  defp v1_token(dir) do
    with {:ok, json} <- File.read(Path.join(dir, "env.json")),
         {:ok, %{"CLAUDE_CODE_OAUTH_TOKEN" => token}} when is_binary(token) and token != "" <-
           Jason.decode(json) do
      {:ok, token}
    else
      _ -> :error
    end
  end

  defp token_file(id), do: Loopyard.path(["accounts", id <> ".token"])

  defp changed(account) do
    Loopyard.broadcast(@topic, {:accounts, :changed})
    account
  end
end
