defmodule Loopyard.Account do
  @moduledoc """
  A Claude subscription. The record holds what can be shown; the token is in a
  separate owner-only file and is read only at the moment a process starts.
  """
  @derive Jason.Encoder
  # `login` is the owner's own note of which Claude login this is (Claude does
  # not say whose a long-lived token is); `signed_at` is when its token came.
  defstruct [:id, :name, :created_at, :limits, :limits_at, :login, :signed_at]
end

defmodule Loopyard.Accounts do
  @moduledoc """
  The Claude accounts Loopyard can run agents on.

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

  @doc "Add an account. The token is checked only for being plausible; its first use proves it."
  def add(name, token) when is_binary(name) and is_binary(token) do
    name = String.trim(name)
    token = String.trim(token)

    cond do
      name == "" ->
        {:error, "Give the account a name."}

      not String.starts_with?(token, "sk-ant-") or String.length(token) < 40 or
          token =~ ~r/\s/ ->
        {:error, "That does not look like a token from `claude setup-token`."}

      true ->
        {:ok, create(name, token)}
    end
  end

  defp create(name, token) do
    now = Loopyard.now()
    account = %Account{id: Loopyard.new_id(), name: name, created_at: now, signed_at: now}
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

  @doc "Whether Claude last said this account may not be used right now."
  def out?(%Account{limits: %{"status" => "rejected"} = info}), do: not reset_passed?(info)
  def out?(_), do: false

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
