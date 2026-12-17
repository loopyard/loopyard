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

  @doc """
  Add an account. The token is checked only for being plausible; its first
  use proves it. With no name it is called Claude, or Claude 2 and so on.
  """
  def add(name, token) when is_binary(name) and is_binary(token) do
    name = String.trim(name)
    token = String.trim(token)

    cond do
      not String.starts_with?(token, "sk-ant-") or String.length(token) < 40 or
          token =~ ~r/\s/ ->
        {:error, "That does not look like a token from `claude setup-token`."}

      true ->
        {:ok, create(if(name == "", do: free_name(), else: name), token)}
    end
  end

  # What an account nobody named is called: Claude, then Claude 2, and so
  # on. Claude does not say whose a long-lived token is, so there is nothing
  # better to call it by until its owner renames it.
  defp free_name(base \\ "Claude") do
    taken = MapSet.new(list(), & &1.name)

    Stream.iterate(1, &(&1 + 1))
    |> Stream.map(&if(&1 == 1, do: base, else: "#{base} #{&1}"))
    |> Enum.find(&(&1 not in taken))
  end

  @doc """
  Add a Codex account, with what `codex login` keeps for a sign-in (its
  `auth.json`, from ChatGPT) or an OpenAI API key. With no name it is called
  Codex, or Codex 2 and so on.
  """
  def add_codex(name, credential) when is_binary(name) and is_binary(credential) do
    name = String.trim(name)

    case codex_credential(credential) do
      {:ok, credential, login} ->
        name = if name == "", do: free_name("Codex"), else: name
        account = create(name, credential, "codex")
        if login, do: note(account.id, login), else: {:ok, account}

      :error ->
        {:error, "That is neither a Codex sign-in nor an OpenAI API key."}
    end
  end

  @doc "A Codex account's new sign-in (or key). Its name and agents stay."
  def renew_codex(id, credential) do
    with %Account{kind: "codex"} = account <- get(id),
         {:ok, credential, _login} <- codex_credential(credential) do
      Loopyard.write_private!(token_file(id), credential)
      {:ok, changed(Store.put(%{account | signed_at: Loopyard.now(), check: nil}))}
    else
      _ -> :error
    end
  end

  # A sign-in as `codex login` writes it (with the address it was made for,
  # when its id token says), or an API key.
  defp codex_credential(text) do
    text = String.trim(text)

    case Jason.decode(text) do
      {:ok, %{"tokens" => %{"refresh_token" => r} = tokens}} when is_binary(r) ->
        {:ok, text, email(tokens["id_token"])}

      {:ok, %{"OPENAI_API_KEY" => key}} when is_binary(key) ->
        {:ok, text, nil}

      _ ->
        if text =~ ~r/\Ask-[A-Za-z0-9_-]{20,}\z/, do: {:ok, text, nil}, else: :error
    end
  end

  # The email an OpenAI id token was issued for. Read, not verified: it is
  # only a label for the owner.
  defp email(jwt) when is_binary(jwt) do
    with [_, body, _] <- String.split(jwt, "."),
         {:ok, json} <- Base.url_decode64(body, padding: false),
         {:ok, %{"email" => email}} when is_binary(email) <- Jason.decode(json) do
      email
    else
      _ -> nil
    end
  end

  defp email(_), do: nil

  @doc "Whether an account runs Codex rather than Claude."
  def codex?(%Account{kind: "codex"}), do: true
  def codex?(_), do: false

  @doc """
  The providers an account can come from, in the order they are offered:
  `{kind, agent, maker}`. The kind is the account's own (nil for Claude).
  """
  def providers, do: [{nil, "Claude", "Anthropic"}, {"codex", "Codex", "OpenAI"}]

  @doc "The coding agent an account runs: \"Claude\" or \"Codex\"."
  def agent_name(account), do: account |> provider() |> elem(1)

  @doc "Who makes it, and so whose sign-in it is: \"Anthropic\" or \"OpenAI\"."
  def maker(account), do: account |> provider() |> elem(2)

  defp provider(account),
    do: List.keyfind(providers(), if(codex?(account), do: "codex"), 0)

  defp create(name, token, kind \\ nil) do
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
    with %Account{} = account <- get(id), name when name != "" <- String.trim(name) do
      {:ok, changed(Store.put(%{account | name: name}))}
    else
      _ -> :error
    end
  end

  @doc "Note which Claude login an account is, for the owner to tell them apart."
  def note(id, login) when is_binary(login) do
    with %Account{} = account <- get(id) do
      login = login |> String.trim() |> String.slice(0, 120)
      {:ok, changed(Store.put(%{account | login: if(login == "", do: nil, else: login)}))}
    else
      _ -> :error
    end
  end

  @doc "Give an account a new token, as after signing in again. Its name and agents stay."
  def renew(id, token) when is_binary(token) do
    with %Account{} = account <- get(id),
         token = String.trim(token),
         true <- String.starts_with?(token, "sk-ant-") and byte_size(token) >= 40,
         false <- token =~ ~r/\s/ do
      Loopyard.write_private!(token_file(id), token)
      {:ok, changed(Store.put(%{account | signed_at: Loopyard.now()}))}
    else
      _ -> :error
    end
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
      if codex?(account),
        do: match?({:ok, _, _}, codex_credential(credential)),
        else: String.starts_with?(credential, "sk-ant-")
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
          do: changed(Store.put(%{account | models_out: out})),
          else: :ok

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

      %Account{} = account ->
        changed(Store.put(%{account | limits: info, limits_at: Loopyard.now()}))

      nil ->
        :ok
    end
  end

  @doc """
  Ask Claude whether the account's token works and what it has left: the
  smallest message there is (one token out, from the smallest model), whose
  answer carries the account's limits. A sign-in token may read nothing
  else. Recorded on the account; answers `:ok` or `{:error, text}`.
  """
  def check(id) do
    case get(id) do
      %Account{kind: "codex"} -> :ok
      _ -> check_claude(id)
    end
  end

  defp check_claude(id) do
    with %Account{} = account <- get(id) do
      {result, info} =
        case token(id) do
          {:ok, "sk-ant-" <> _ = token} -> ask(token)
          _ -> {{:refused, "It has no working sign-in. Sign in again."}, nil}
        end

      account = if info, do: %{account | limits: info, limits_at: Loopyard.now()}, else: account

      check =
        case result do
          :ok -> %{"ok" => true, "at" => Loopyard.now()}
          {:refused, text} -> %{"ok" => false, "at" => Loopyard.now(), "error" => text}
          {:error, text} -> %{"ok" => nil, "at" => Loopyard.now(), "error" => text}
        end

      changed(Store.put(%{account | check: check}))
      if check["ok"], do: :ok, else: {:error, check["error"]}
    else
      nil -> {:error, "No such account."}
    end
  end

  # The limits Claude sends with every answer, as headers, in the shape of
  # the `rate_limit_info` Claude Code reports.
  @windows %{
    "5h" => "five_hour",
    "7d" => "seven_day",
    "7d_sonnet" => "seven_day_sonnet",
    "7d_opus" => "seven_day_opus",
    "overage" => "seven_day_overage_included"
  }

  defp limits(headers) do
    h = Map.new(headers, fn {k, v} -> {String.downcase(to_string(k)), to_string(v)} end)
    get = &h["anthropic-ratelimit-unified-" <> &1]

    windows =
      for {short, name} <- @windows, used = number(get.(short <> "-utilization")), into: %{} do
        {name,
         %{
           "utilization" => used,
           "resetsAt" => integer(get.(short <> "-reset")),
           "status" => get.(short <> "-status")
         }}
      end

    if get.("status") do
      claim = get.("representative-claim")

      %{
        "status" => get.("status"),
        "resetsAt" => integer(get.("reset")),
        "rateLimitType" => claim,
        "utilization" => get_in(windows, [claim, "utilization"]),
        "overageStatus" => get.("overage-status"),
        "overageDisabledReason" => get.("overage-disabled-reason"),
        "unifiedWindows" => windows
      }
      |> Map.reject(fn {_, v} -> is_nil(v) end)
    end
  end

  defp number(nil), do: nil

  defp number(text) do
    case Float.parse(text) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp integer(nil), do: nil

  defp integer(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> nil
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

  @check_url ~c"https://api.anthropic.com/v1/messages"

  defp ask(token) do
    body =
      Jason.encode!(%{
        model: "claude-haiku-5-5",
        max_tokens: 1,
        system: "You are Claude Code, Anthropic's official CLI for Claude.",
        messages: [%{role: "user", content: "hi"}]
      })

    headers = [
      {~c"authorization", ~c"Bearer " ++ String.to_charlist(token)},
      {~c"anthropic-version", ~c"2023-06-01"},
      {~c"anthropic-beta", ~c"oauth-2025-04-20"}
    ]

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(
           :post,
           {@check_url, headers, ~c"application/json", body},
           [timeout: 30_000, connect_timeout: 10_000, ssl: ssl],
           body_format: :binary
         ) do
      # At its limit (429), the token still works: the limits say the rest.
      {:ok, {{_, status, _}, headers, _body}} when status in 200..299 or status == 429 ->
        {:ok, limits(headers)}

      {:ok, {{_, status, _}, _, _}} when status in [401, 403] ->
        {{:refused, "Claude refused this sign-in. Sign in again."}, nil}

      {:ok, {{_, status, _}, headers, _}} ->
        {{:error, "Claude answered #{status}."}, limits(headers)}

      {:error, _} ->
        {{:error, "Could not reach Claude to check."}, nil}
    end
  end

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
