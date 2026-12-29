defmodule Loopyard.Machine do
  @moduledoc """
  A machine a runner runs on.

  `key` is the pin (`Loopyard.Pin`) of the machine's own key, which its
  runner proves it holds on the machine link, directly or through the
  relay (`Loopyard.RunnerLink`): set when an owner allows it in
  (`Loopyard.Machines.allow/2`). This server's own machine has none: its
  runner proves the join token kept in an owner-only file
  (`Loopyard.Machines.local_token/0`) through the socket file.

  `roots` are the folders its runner said it may start agents in, and `home`
  its home folder, both as the runner last said when it attached; nil when it
  did not say (a runner from before roots were said).

  `terminal` is the server's switch for opening a shell on it from here
  (`Loopyard.Terminals`): on unless an owner turned it off. The machine's
  own say comes first: one started with `--no-shell` refuses a shell
  whatever this says.

  `screen` is the same switch for its screen (`Loopyard.Screens`), with
  `--no-screen` as the machine's own say.

  `awake` is whether its runner keeps it from sleeping while it runs
  (`LoopyardRunner.Awake`): on unless an owner turned it off, and sent to
  the runner (`{:set_awake, on}`) as it attaches and when it changes.
  `--no-awake` is the machine's own say.
  """
  @derive Jason.Encoder
  defstruct [
    :id,
    :name,
    :key,
    :created_at,
    :roots,
    :home,
    local: false,
    terminal: true,
    screen: true,
    awake: true
  ]
end

defmodule Loopyard.MachineRequest do
  @moduledoc """
  A machine asking to join, made when its runner runs a command
  (`Loopyard.Machines.ask/4`) and kept until an owner answers it or it runs
  out an hour later (`expires_at`).

  It is bound to the key the runner showed (`key`, the pin of its
  certificate): allowing it lets in that key and no other, the one whose
  end Terminal printed on that machine. `code_hash` is the SHA-256 of the
  command's code, which the runner keeps and asks after its request by;
  the code itself is not kept. `machine_id` is the machine a line made to
  set one up again was for (nil for a new one).

  What a person needs to decide is all it holds: the Mac's name, its model
  and macOS (`model`, `system`), how it reached the server (`via`
  `"direct"` from `from`, or `"relayed"`) and when. `answer` is nil while
  it asks, then `"allowed"` (with `machine`, the machine it became) or
  `"refused"`; an answered request stays until it runs out, so a runner
  that was away (restarted, or its network gone a while) still hears it.
  """
  defstruct [
    :id,
    :code_hash,
    :key,
    :name,
    :model,
    :system,
    :via,
    :from,
    :machine_id,
    :created_at,
    :expires_at,
    :answer,
    :answered_by,
    :machine
  ]
end

defmodule Loopyard.Machines do
  @moduledoc """
  The machines Loopyard knows and which of them have a runner attached now.

  A machine is whatever a runner runs on; this Mac is one like any other.

  ## Joining: a line, then an owner's Allow

  Another machine is let in by hand, as a device is. The Add a machine page
  gives an owner a line with a code that works once, for an hour
  (`invite/2`). Run on the other Mac, the line installs Loopyard and its
  runner makes the machine's own key and asks (`ask/4`): it shows the code,
  the Mac's name, model and macOS, and the certificate of that key. The
  code is spent then, and what it buys is the request, not a place: the
  machine is in only once an owner presses Allow (`allow/2`), wherever
  they are signed in, after comparing the end of the key on the card with
  the one Terminal printed. Not mine refuses it (`refuse/2`).

  Why the code stays, now that a person allows each machine: it bounds who
  can ask at all. Without it anyone who reached the server's address could
  fill the list with requests, and an owner could be asked to allow
  something they never started. With it, a request exists only because an
  owner made a line in the last hour, and one line makes one request.

  What an unallowed machine has: nothing. Its key is not among the
  machines (`by_key/1`), so the machine link turns it away in the TLS
  handshake before any message, and it is never handed accounts, agents,
  folders or the relay's address. It can ask after its own request and
  nothing else (`answer/2`, by the code it holds and the key it showed),
  and that tells it only whether it is waiting, allowed (and the name it
  was given), refused or run out. At most ten machines ask at once, and a
  request runs out an hour after it was made, the same as a line.

  The runner waits over the same pinned https it asked by, asking every
  few seconds while the server holds each question for up to ten seconds
  (`await/3`), so an Allow is heard at once and nothing loops hot. It does
  not use the machine link to wait: an unallowed key never reaches the
  machine handler.

  A machine already here that runs a line again with the key it has is
  the same machine, and nothing needs allowing. A line made to set one up
  again (`invite/2` with its id) asks the same way; allowing it gives that
  machine the new key and lets go of a runner holding the old one.

  Removing a machine, or giving its key to another, cuts the link of the
  runner holding it at once (`drop/1`), and its agents are told it went;
  its kernel's link is closed from this end too (`Loopyard.Kernels.close/1`),
  whether or not its runner was attached, and dialling again it is turned
  away.
  A removed machine's runner is told so first (`{:removed, name}`), and
  stops; one away then finds its key unknown, says so once, and asks
  again only every few minutes (`LoopyardRunner.Link`), and so does its
  kernel (`Keel.Link`'s `unknown_ms:`).
  """
  require Logger
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: [:relay, :links]

  alias Loopyard.{Machine, MachineRequest, People, Person, Store}

  @topic "machines"
  @local "local"
  # How long a command works.
  @invite_ms 60 * 60_000
  # How long a machine asks before its request runs out.
  @ask_ms 60 * 60_000
  # How many machines may ask at once.
  @most_asking 10
  # How long an answered or run-out request is kept, for a runner that was
  # away to hear what became of it.
  @kept_ms 24 * 60 * 60_000
  # How often this server's own addresses are looked at, for runners
  # elsewhere to hear when they change (`handle_info({:addresses, _}, _)`).
  @addresses_ms 30_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  def get(id), do: Store.get(Machine, id)

  @doc "Every machine with what is known about it right now."
  def list do
    for machine <- Store.all(Machine) do
      attached = live(machine.id)

      %{
        machine: machine,
        attached: attached != nil,
        # A runner that came with another version's vocabulary and was refused.
        outdated: attached == nil and live({:turned_away, machine.id}) != nil,
        # Why its runner was last turned away at the door while none is
        # attached: `:needs_remote_access` (through the relay, unpaid).
        refused: if(attached == nil, do: live({:refused, machine.id})),
        # The build its runner stopped to start, while none is attached:
        # the new build is starting, or the one before is coming back.
        switching: if(attached == nil, do: switching(machine.id)),
        # How many of its processes run on through a switch, held by
        # their keepers: as its runner said when it stopped to switch,
        # else as its vitals say now.
        kept: kept(attached, machine.id),
        # How its runner is linked now: `:local` (the socket file on this
        # machine), `:direct` (the machine link) or `:relayed` (the machine
        # link through the relay); nil when none is attached.
        via: attached[:via],
        facts: attached[:facts] || %{},
        vitals: attached[:vitals]
      }
    end
  end

  @doc """
  The machine a link's host names, `{:ok, id}`, or nil. What a machine
  says it is called on its networks comes first (its Bonjour name and
  hostname, with `.local` or without, and its addresses), then its name
  here (`Brad's Mac mini` is `brads-mac-mini`), which two machines may
  share but for a capital. One that fits two machines equally names
  neither.
  """
  def named(host, machines \\ list()) when is_binary(host) do
    wanted = bare(host)

    Enum.find_value([&said_names/1, &[slug(&1.machine.name)]], fn names ->
      case Enum.filter(machines, &(wanted in names.(&1))) do
        [] -> nil
        [m] -> {:ok, m.machine.id}
        _several -> :neither
      end
    end)
    |> case do
      {:ok, id} -> {:ok, id}
      _ -> nil
    end
  end

  defp said_names(%{facts: facts}) do
    said = List.wrap(facts["names"]) ++ [facts["hostname"], facts["address"], facts["seen_at"]]
    for name <- said, is_binary(name), name != "", do: bare(name)
  end

  defp slug(name) do
    name
    |> String.replace(~r/['’]/u, "")
    |> String.replace(~r/[^\p{L}\p{N}.]+/u, "-")
    |> bare()
  end

  defp bare(host),
    do: host |> String.downcase() |> String.replace(~r/\.(local|localdomain|lan|home)\.?$/, "")

  def attached?(id), do: live(id) != nil

  # How long a machine that stopped to switch builds is said to be
  # updating: the new build's deadline and the start after it, with room.
  # After that it is offline like any other.
  @switching_ms 10 * 60_000

  defp switching(id) do
    case live({:switching, id}) do
      {build, at, _kept} -> if System.monotonic_time(:millisecond) - at < @switching_ms, do: build
      nil -> nil
    end
  end

  defp kept(nil, id) do
    case live({:switching, id}) do
      {_build, _at, kept} -> kept
      nil -> 0
    end
  end

  defp kept(attached, _id) do
    case attached[:vitals] do
      %{"procs" => rows} when is_list(rows) ->
        Enum.count(rows, &(is_map(&1) and &1["kept"] == true))

      _ ->
        0
    end
  end

  @doc "What the runner attached as `id` said about itself; empty when none is."
  def facts(id), do: (live(id) || %{})[:facts] || %{}

  @doc """
  The folders a machine's runner may start agents in, as absolute paths, or
  nil when that is not known (no runner has said, or one from before roots
  were said attached last). Nil means unknown: do not restrict.

  Kept from the last attach, so it is known while the runner is away. It is
  where agents may START; Claude Code in an allowed folder can still reach
  the rest of the machine, subject to its own permission prompts.
  """
  @spec roots(String.t()) :: [String.t()] | nil
  def roots(machine_id) do
    case get(machine_id) do
      %Machine{roots: roots} when is_list(roots) -> roots
      _ -> nil
    end
  end

  @doc "Whether `folder` (absolute, or `~/...` on that machine) is inside one of `roots`."
  @spec allows?([String.t()] | nil, String.t(), String.t() | nil) :: boolean()
  def allows?(nil, _folder, _home), do: true

  def allows?(roots, folder, home) when is_list(roots) and is_binary(folder) do
    full = Loopyard.Inference.Context.expand(folder, home)

    Path.type(full) == :absolute and
      Enum.any?(roots, &LoopyardRunner.Roots.within?(Path.expand(full), &1))
  end

  @doc """
  A code another machine joins with: it works once, for an hour. Given a
  machine, the code joins that one again (set up afresh, or moved to new
  hardware): the key it joins with replaces the one it had.

  `replacing` is the code the same page made before, if it did: one made
  for the same purpose (a new machine, or this machine again) and not yet
  used is cancelled, so one line at a time works for it. A code for
  anything else is left alone.
  """
  def invite(id \\ nil, replacing \\ nil)

  def invite(@local, _replacing), do: {:error, "This machine is joined by Loopyard itself."}

  def invite(id, replacing) do
    meant = id && get(id)

    if id != nil and meant == nil do
      {:error, "There is no such machine."}
    else
      with {:ok, ^meant} <- invitation(replacing), do: Loopyard.Links.cancel(replacing)
      attrs = if meant, do: %{machine_id: meant.id}, else: %{}
      Loopyard.Links.mint("machine", attrs, @invite_ms)
    end
  end

  @doc "How long a command works, in milliseconds."
  def invite_ms, do: @invite_ms

  @doc """
  The command an owner's Add a machine shows as it opens: the one this
  owner made for a new machine that still works, else a new one. So the
  page reloaded, opened again after a reconnect or on another device shows
  the same command, and never cancels one just pasted; and one owner has
  at most one live command for a new machine at a time.

  `{:ok, %{code:, expires_at:, request:}}`. `request` is the request that
  command made, while it asks: the page opened again then is at Allow,
  with that card. A command that was used, ran out, or whose request was
  answered makes way for a new one. `{:error, text}` for anyone not an
  owner.

  The code is kept, owner-only, beside the machines (`commands/<person>`),
  for as long as it can be shown; the link itself is kept by its hash only
  (`Loopyard.Links`).
  """
  def command(%Person{} = person) do
    if People.owner?(person),
      do: GenServer.call(__MODULE__, {:command, person.id}),
      else: {:error, "Only an owner can add a machine."}
  end

  defp command_file(person_id), do: Loopyard.path(["machines", "commands", person_id])

  defp kept_command(person_id) do
    with true <- Loopyard.id?(person_id),
         {:ok, code} <- File.read(command_file(person_id)) do
      String.trim(code)
    else
      _ -> nil
    end
  end

  @doc """
  What a code is for, without using it: `{:ok, machine | nil}` (nil
  for a new machine), or `:error` when it is unknown, spent or run out.
  """
  def invitation(code) do
    # A code of another kind (an invitation, a device asking) is no code.
    case Loopyard.Links.peek(code) do
      {:ok, %{"kind" => "machine"} = record} ->
        case record["machine_id"] do
          nil -> {:ok, nil}
          id -> if machine = get(id), do: {:ok, machine}, else: :error
        end

      _ ->
        :error
    end
  end

  @doc """
  A runner asking to join with the code in its line: the machine's `name`
  (its host's), the certificate (DER) of its own key, and `info`, what
  helps a person decide (`model`, `system`, and how it came: `via`
  `:direct` from `from`, or `:relayed`).

  `{:ok, %MachineRequest{}}` when it now waits to be allowed: the code is
  spent on it. Asking again with the same code and the same key (the
  runner started again while it waited) is that request again; the same
  code with another key is turned away, so one line makes one request.
  `{:ok, %Machine{}}` when the key is already this machine's (the line run
  twice): it is that machine, with nothing to allow. `{:error, text}`
  otherwise.
  """
  def ask(code, name, certificate, info \\ %{}) do
    with {:ok, pin} <- key_pin(certificate),
         {:ok, name} <- machine_name(name) do
      GenServer.call(__MODULE__, {:ask, code, name, pin, info})
    end
  end

  @doc """
  What became of the request made with `code` by the runner holding the
  key `pin`: `{:asking, request}`, `{:allowed, machine}`, `:refused`,
  `:expired`, or `:unknown` (no such request for that key, or the machine
  it became was removed since). Only the runner that asked can learn it:
  both the code and the key must be its.
  """
  def answer(code, pin) when is_binary(code) and is_binary(pin) do
    case asked(code, pin) do
      nil ->
        :unknown

      %MachineRequest{answer: "allowed", machine: id} ->
        if machine = get(id), do: {:allowed, machine}, else: :unknown

      %MachineRequest{answer: "refused"} ->
        :refused

      %MachineRequest{} = request ->
        if expired?(request), do: :expired, else: {:asking, request}
    end
  end

  def answer(_code, _pin), do: :unknown

  @doc """
  `answer/2`, waiting up to `ms` for it to change while it is still
  asking: an Allow or a Not mine is said at once, and the request running
  out ends the wait. For the runner's question over https, which the
  server holds rather than have it ask again and again.
  """
  def await(code, pin, ms) do
    case answer(code, pin) do
      {:asking, %MachineRequest{id: id} = request} ->
        subscribe()
        left = max(request.expires_at - Loopyard.now(), 0) + 50

        receive do
          {:machines, {:answered, ^id}} -> :ok
        after
          min(ms, left) -> :ok
        end

        Loopyard.unsubscribe(@topic)
        answer(code, pin)

      other ->
        other
    end
  end

  @doc "The machines asking to join now, oldest first."
  def requests do
    now = Loopyard.now()

    MachineRequest
    |> Store.all()
    |> Enum.filter(&(&1.answer == nil and &1.expires_at > now))
  end

  @doc "A machine asking to join, by its id, while it asks; nil otherwise."
  def request(id) do
    case Store.get(MachineRequest, id) do
      %MachineRequest{answer: nil} = request -> if expired?(request), do: nil, else: request
      _ -> nil
    end
  end

  @doc """
  Let the machine asking as `id` in, with the key it asked with: an owner's
  to do. `{:ok, machine}` or `{:error, text}`.
  """
  def allow(id, %Person{} = person) do
    if People.owner?(person),
      do: GenServer.call(__MODULE__, {:allow, id, person.id}),
      else: {:error, "Only an owner can allow a machine."}
  end

  @doc """
  Turn the machine asking as `id` away: its runner is told, and stops. An
  owner's to do. `:ok` or `{:error, text}`.
  """
  def refuse(id, %Person{} = person) do
    if People.owner?(person),
      do: GenServer.call(__MODULE__, {:refuse, id, person.id}),
      else: {:error, "Only an owner can turn a machine away."}
  end

  @doc "How long a machine asks before its request runs out, in milliseconds."
  def ask_ms, do: @ask_ms

  defp asked(code, pin) do
    hash = code_hash(code)

    Enum.find(Store.all(MachineRequest), fn request ->
      Plug.Crypto.secure_compare(request.code_hash, hash) and
        Plug.Crypto.secure_compare(request.key, pin)
    end)
  end

  defp by_code(code) do
    hash = code_hash(code)
    Enum.find(Store.all(MachineRequest), &Plug.Crypto.secure_compare(&1.code_hash, hash))
  end

  defp code_hash(code) when is_binary(code),
    do: :crypto.hash(:sha256, code) |> Base.url_encode64(padding: false)

  defp code_hash(_), do: ""

  defp expired?(%MachineRequest{expires_at: at}), do: at <= Loopyard.now()

  defp key_pin(certificate) when is_binary(certificate) and byte_size(certificate) <= 16_384 do
    {:ok, Loopyard.Pin.of_cert(certificate)}
  rescue
    _ -> {:error, "That is not a certificate."}
  end

  defp key_pin(_), do: {:error, "That is not a certificate."}

  defp machine_name(name) when is_binary(name) do
    name = name |> String.trim() |> String.slice(0, 80)

    if name == "" or not String.valid?(name),
      do: {:error, "Give the machine a name."},
      else: {:ok, name}
  end

  defp machine_name(_), do: {:error, "Give the machine a name."}

  @doc "The machine a key's pin belongs to, or nil."
  def by_key(pin) when is_binary(pin) do
    Enum.find(Store.all(Machine), fn
      %Machine{key: key} when is_binary(key) -> Plug.Crypto.secure_compare(key, pin)
      _ -> false
    end)
  end

  def by_key(_), do: nil

  @doc "Call a machine something else."
  def rename(id, name) do
    with {:ok, name} <- machine_name(name),
         %Machine{} = machine <- get(id) || {:error, "There is no such machine."} do
      Store.put(%{machine | name: name})
      Loopyard.broadcast(@topic, {:machines, :changed})
      :ok
    end
  end

  @doc """
  Turn Terminal on or off for machine `id` from the server's side, an
  owner's to do (`Loopyard.Terminals`). Turning it off ends every
  terminal open on it at once.
  """
  def set_terminal(id, on, %Person{} = person) when is_boolean(on) do
    cond do
      not People.owner?(person) ->
        {:error, "Only an owner changes this."}

      Store.update(Machine, id, &%{&1 | terminal: on}) == nil ->
        {:error, "There is no such machine."}

      true ->
        Loopyard.broadcast(@topic, {:machines, :changed})
        :ok
    end
  end

  @doc """
  Turn Screen on or off for machine `id` from the server's side, an
  owner's to do (`Loopyard.Screens`). Turning it off ends every screen
  open on it at once.
  """
  def set_screen(id, on, %Person{} = person) when is_boolean(on) do
    cond do
      not People.owner?(person) ->
        {:error, "Only an owner changes this."}

      Store.update(Machine, id, &%{&1 | screen: on}) == nil ->
        {:error, "There is no such machine."}

      true ->
        Loopyard.broadcast(@topic, {:machines, :changed})
        :ok
    end
  end

  @doc """
  Keep machine `id` awake while its runner runs, or not, an owner's to do
  (`LoopyardRunner.Awake`). Kept here, and said to its runner at once if
  it is attached and offers it; one attached later is told as it attaches.
  """
  def set_awake(id, on, %Person{} = person) when is_boolean(on) do
    cond do
      not People.owner?(person) ->
        {:error, "Only an owner changes this."}

      Store.update(Machine, id, &%{&1 | awake: on}) == nil ->
        {:error, "There is no such machine."}

      true ->
        if awake_offered?(facts(id)), do: send_to(id, {:set_awake, on})
        Loopyard.broadcast(@topic, {:machines, :changed})
        :ok
    end
  end

  # Whether a runner says it can be kept awake: one from before it says
  # nothing, and is sent nothing.
  defp awake_offered?(facts), do: is_map(facts) and is_map_key(facts["services"] || %{}, "awake")

  def remove(@local), do: {:error, "This machine cannot be removed."}

  def remove(id) do
    GenServer.call(__MODULE__, {:remove, id})
    # Its key is gone from the store now, so the kernel dialling again is
    # turned away.
    Loopyard.Kernels.close(id)
    Loopyard.Vitals.forget(id)
    Loopyard.WireWatch.forget(id)
    Loopyard.broadcast(@topic, {:machines, :changed})
    :ok
  end

  @doc """
  The machine Loopyard itself runs on. Made on first use; its join token is
  kept in an owner-only file so the local runner can be started with it.
  """
  def local do
    case get(@local) do
      %Machine{} = machine ->
        machine

      nil ->
        {:ok, host} = :inet.gethostname()

        machine = %Machine{
          id: @local,
          name: to_string(host),
          created_at: Loopyard.now(),
          local: true
        }

        Store.put(machine)
        Loopyard.write_private!(local_token_file(), new_token())
        Loopyard.broadcast(@topic, {:machines, :changed})
        machine
    end
  end

  def local_token_file, do: Loopyard.path(["machines", "local.token"])

  @doc """
  The local machine's join token, as its runner reads it from
  `local_token_file/0`. A file that is gone or too short to be one (a home
  restored without it, a write cut short) is replaced by a new token, so
  the local runner can always be let in.
  """
  def local_token do
    local()

    # Trimmed as the runner reads it (`--token-file`), so a file someone
    # ended with a newline is the same token on both sides.
    with {:ok, raw} <- File.read(local_token_file()),
         token = String.trim(raw),
         true <- byte_size(token) >= 32 do
      token
    else
      _ ->
        token = new_token()
        Loopyard.write_private!(local_token_file(), token)
        token
    end
  end

  defp new_token, do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

  # --- the live side ---
  #
  # Which runners are attached is kept in a table anyone can read, so sending
  # to a machine never has to wait on this process (an agent may be sending
  # while this process is busy telling agents a machine attached).

  @live :loopyard_machines_live

  defp live(id) do
    case :ets.lookup(@live, id) do
      [{^id, attached}] -> attached
      [] -> nil
    end
  end

  @doc """
  A runner for `id` is attached through `pid`, linked `via` `:local`,
  `:direct` or `:relayed`, and said this about itself.
  """
  def attach(id, pid, facts, procs, via) when via in [:local, :direct, :relayed],
    do: GenServer.call(__MODULE__, {:attach, id, pid, facts, procs, via})

  @doc """
  A runner for `id` was turned away at the door for `reason`
  (`:needs_remote_access`): said on the Machines page until one attaches.
  """
  def refused(id, reason), do: GenServer.cast(__MODULE__, {:refused, id, reason})

  def vitals(id, report) do
    # The history of what it takes is kept apart (`Loopyard.Vitals`).
    Loopyard.Vitals.record(id, report)
    Loopyard.WireWatch.remote(id, report["link"])
    services(id, report["services"])
    GenServer.cast(__MODULE__, {:vitals, id, report})
  end

  # What the machine offers, as its runner says with its vitals (Screen
  # Sharing turned on or off at that Mac): its "services" fact, changed
  # only when it differs, so the pages and open screens hear a change and
  # nothing else.
  defp services(id, said) when is_map(said) and map_size(said) <= 8 do
    plain? = Enum.all?(said, fn {k, v} -> is_binary(k) and is_binary(v) end)

    if plain? and facts(id)["services"] != said,
      do: learned(id, &Map.put(&1, "services", said))
  end

  defp services(_id, _said), do: :ok

  @doc """
  What changed about a machine since its runner said hello, as learned here
  (an agent installed on it): merged into its facts until it says hello again.
  """
  def learned(id, fun) when is_function(fun, 1),
    do: GenServer.cast(__MODULE__, {:learned, id, fun})

  @doc """
  Whether `id` starts at login, as launchd on it says now
  (`LoopyardRunner.Login.report/2`): its "login" fact, until it says hello
  again.
  """
  def login(id, report) when is_map(report), do: learned(id, &Map.put(&1, "login", report))

  @doc """
  What machine `id` has of each coding agent now, as its runner says after
  a daily look for a newer release, an install or a version marked bad
  (`LoopyardRunner.Tools.report/0`): "versions", "bad" and "checked" in
  its "acp" fact, until it says hello again.
  """
  def tools(id, report) when is_map(report) do
    learned(id, fn facts ->
      case facts["acp"] do
        %{} = acp ->
          Map.put(
            facts,
            "acp",
            Map.merge(acp, Map.take(report, ~w(versions bad checked follows failed node runs)))
          )

        _ ->
          facts
      end
    end)
  end

  @doc """
  Turn starting at login on or off for machine `id`, an owner's to do. This
  server's own machine is this server's launchd agent, changed here; any
  other is its runner's, asked over its link (`{:set_login, on}`), which
  answers with what is true then (`login/2`). `:unavailable` for a runner
  that does not say it can (one from before this was added) and
  `:offline` for one not attached.
  """
  def set_login(@local, on) when is_boolean(on) do
    login(
      @local,
      LoopyardRunner.Login.set(server_login(), on, Application.get_env(:loopyard, :login_spec))
    )
  end

  def set_login(id, on) when is_boolean(on) do
    cond do
      not attached?(id) -> :offline
      facts(id)["login"] == nil -> :unavailable
      true -> send_to(id, {:set_login, on})
    end
  end

  @doc """
  Where taking this server's build stands on machine `id`, as its runner
  says (`{:update, report}`): its "update" fact, until it says hello again.
  """
  def update(id, report) when is_map(report) do
    # Switching: the runner stops next, and the new build has until its
    # deadline to attach. Kept while it is away, so the page says it is
    # updating rather than only that nothing is attached.
    with %{"state" => "switching", "build" => build} when is_binary(build) <- report do
      kept = if is_integer(report["kept"]) and report["kept"] > 0, do: report["kept"], else: 0
      GenServer.cast(__MODULE__, {:switching, id, build, kept})
    end

    learned(id, &Map.put(&1, "update", report))
  end

  @doc """
  Offer this server's build to machine `id`: `:now` (Update now, which
  stops the agents running there), `:retry` (Try again, after it went
  back from this build), both an owner's to do, or `:idle` (its turn in
  the pass after a deploy, `Loopyard.Updates`: it takes it when nothing
  there would be cut, as it does when offered at its hello). `:ok`, `:offline`, or
  `:unavailable` when its runner cannot take a build this way or this
  server has none for it.
  """
  def offer_build(@local, :now), do: Loopyard.LocalRunner.replace_now()
  def offer_build(@local, :idle), do: Loopyard.LocalRunner.follow()

  def offer_build(id, how) when how in [:now, :retry, :idle] do
    facts = facts(id)

    cond do
      # Its kernel is this server's: what it waits for, or went back from,
      # is a bundle (`Loopyard.KernelLink`), whether its runner is attached
      # or not.
      kernel_here?(id) ->
        bundle_again(id, how)

      not attached?(id) ->
        :offline

      not upgradable?(facts) ->
        :unavailable

      offer = Loopyard.Builds.offer(facts["program"]) ->
        offering(id, offer, how)

      true ->
        :unavailable
    end
  end

  @doc """
  Whether machine `id`'s kernel is this server's, and linked: it takes
  runner code as bundles over the kernel link.
  """
  def kernel_here?(id) do
    match?(
      %{connected: true, about: %{"build" => build}} when is_binary(build),
      Loopyard.Kernels.get(id)
    ) and
      Loopyard.Kernels.get(id).about["build"] == own_kernel()
  end

  defp bundle_again(id, how) do
    result =
      case how do
        :now -> Loopyard.KernelLink.now(id)
        :retry -> Loopyard.KernelLink.retry(id)
        :idle -> Loopyard.KernelLink.offer_again(id)
      end

    if result == :ok, do: :ok, else: :unavailable
  end

  defp upgradable?(facts), do: is_binary(facts["build"]) and is_binary(facts["program"])

  @doc """
  Whether machine `facts` need this server's program, not only its
  bundle: a runner with no kernel (it is its program, `LoopyardRunner.Upgrade`),
  or one whose kernel (runtime, Tether, the kernel's code) is not this
  server's. A kernel that is this server's takes runner code as bundles
  over the kernel link, and its program is never replaced for that.
  """
  def program_differs?(facts) do
    case facts["kernel"] do
      %{"build" => build} when is_binary(build) -> build != own_kernel()
      _ -> true
    end
  end

  # This server's kernel, as its own program carries it.
  defp own_kernel, do: LoopyardKernel.about()["build"]

  defp offering(id, offer, how) do
    learned(id, &Map.put(&1, "update", %{"state" => "asked", "build" => offer.build}))
    send_to(id, {:run_build, offer.build, offer.sha, offer.size, how})
  end

  # A runner that attached: a build on trial is acknowledged (it attached,
  # which is what it had to prove), and one that is not this server's is
  # offered this server's. Worked out apart from this process: the first
  # offer hashes the program.
  defp offer_on_attach(id, pid, facts, via) when via != :local do
    if upgradable?(facts) do
      Task.start(fn ->
        if match?(%{"state" => "trying"}, facts["update"]),
          do: send(pid, {:send, {:build_good, facts["build"]}})

        had = facts["build"]

        # Only once the pass over the machines has reached this one
        # (`Loopyard.Updates.may_take?/1`): a new program meets one
        # machine at a time, this server's own first.
        case program_differs?(facts) && Loopyard.Updates.may_take?(id) &&
               Loopyard.Builds.offer(facts["program"]) do
          %{build: build} = offer when build != had ->
            send(pid, {:send, {:run_build, build, offer.sha, offer.size, :idle}})

          _ ->
            :ok
        end
      end)
    end

    :ok
  end

  defp offer_on_attach(_id, _pid, _facts, _via), do: :ok

  # This server, as launchd knows it: by the port it serves on.
  defp server_login, do: {:server, Application.get_env(:loopyard, :port) || 4040}

  @doc """
  Let go of every runner linked `via` (`:relayed`): each meets the door
  again as it links back. For when remote access stops covering machines
  (`Loopyard.Remote.Shop`).
  """
  def cut(via) when via in [:local, :direct, :relayed],
    do: GenServer.call(__MODULE__, {:cut, via})

  @doc "A runner for `id` spoke vocabulary version `wire`, not ours, and was refused."
  def turned_away(id, wire), do: GenServer.cast(__MODULE__, {:turned_away, id, wire})

  @doc "The process holding the link to a machine's runner, or nil when none is attached."
  def runner(id) do
    case live(id) do
      %{pid: pid} -> pid
      nil -> nil
    end
  end

  @doc "Send a term to a machine's runner. `:offline` when none is attached."
  def send_to(id, term) do
    case live(id) do
      %{pid: pid} ->
        send(pid, {:send, term})
        :ok

      nil ->
        :offline
    end
  end

  @impl true
  def init(nil) do
    :ets.new(@live, [:named_table, :set, :protected, read_concurrency: true])
    Loopyard.Remote.subscribe()
    Process.send_after(self(), {:addresses, :again}, @addresses_ms)
    {:ok, %{relay: Loopyard.Remote.address(), links: Loopyard.RunnerLink.addresses()}}
  end

  @doc """
  Look at this server's addresses now, rather than at the next look
  (every half minute), and tell every runner elsewhere if they changed.
  """
  def look_at_addresses, do: send(__MODULE__, {:addresses, :now})

  @impl true
  # A machine removed while its runner was on its way in is let go, not
  # attached.
  def handle_call({:attach, id, pid, facts, procs, via}, _from, state) do
    if get(id),
      do: attach_now(id, pid, facts, procs, via, state),
      else: send(pid, :close)

    {:reply, :ok, state}
  end

  # One at a time, so two runners asking with one code at once make one
  # request, and two Allows of one request make one machine.
  def handle_call({:ask, code, name, pin, info}, _from, state) do
    sweep_requests()

    reply =
      case by_code(code) do
        # The same runner asking again (it started again while it waited):
        # what became of its request.
        %MachineRequest{key: key} when key == pin ->
          case answer(code, pin) do
            {:asking, request} ->
              {:ok, request}

            {:allowed, machine} ->
              {:ok, machine}

            :refused ->
              {:error,
               "This Mac was not allowed. To ask again, open Add a machine for a new command."}

            _ ->
              {:error,
               "This Mac's request ran out. To ask again, open Add a machine for a new command."}
          end

        %MachineRequest{} ->
          {:error,
           "That command was already run on another Mac: it adds one Mac. " <>
             "Open Add a machine for a new one."}

        nil ->
          new_request(code, name, pin, info)
      end

    {:reply, reply, state}
  end

  # One at a time, so two pages opening at once show one command.
  def handle_call({:command, by}, _from, state) do
    kept = kept_command(by)

    shown =
      with code when is_binary(code) <- kept,
           {:ok, %{"kind" => "machine", "expires_at" => at} = record} <- Loopyard.Links.peek(code),
           nil <- record["machine_id"] do
        %{code: code, expires_at: at, request: nil}
      else
        _ ->
          case kept && by_code(kept) do
            %MachineRequest{answer: nil} = request ->
              if expired?(request),
                do: nil,
                else: %{code: kept, expires_at: request.expires_at, request: request}

            _ ->
              nil
          end
      end

    shown =
      shown ||
        (
          code = Loopyard.Links.mint("machine", %{by: by}, @invite_ms)
          if Loopyard.id?(by), do: Loopyard.write_private!(command_file(by), code)
          %{code: code, expires_at: Loopyard.now() + @invite_ms, request: nil}
        )

    {:reply, {:ok, shown}, state}
  end

  def handle_call({:allow, id, by}, _from, state) do
    reply =
      with %MachineRequest{} = request <- request(id) || {:error, gone()},
           meant = request.machine_id && get(request.machine_id),
           :ok <- still_there(request, meant) do
        machine = seat(meant, request.name, request.key)

        Store.put(%{
          request
          | answer: "allowed",
            answered_by: by,
            machine: machine.id
        })

        answered(request.id)
        {:ok, machine}
      end

    {:reply, reply, state}
  end

  def handle_call({:refuse, id, by}, _from, state) do
    reply =
      case request(id) do
        %MachineRequest{} = request ->
          Store.put(%{request | answer: "refused", answered_by: by})
          answered(request.id)
          :ok

        nil ->
          {:error, gone()}
      end

    {:reply, reply, state}
  end

  # Its key goes first, so the runner let go is not let back in. The
  # runner is told why before its link is closed (in order, on the one
  # process that holds it), so it stops rather than asking again.
  def handle_call({:remove, id}, _from, state) do
    Store.delete(Machine, id)
    with %{pid: pid} <- live(id), do: send(pid, {:send, {:removed, Loopyard.name()}})
    drop(id)
    {:reply, :ok, state}
  end

  def handle_call({:cut, via}, _from, state) do
    for {id, %{via: ^via}} <- :ets.tab2list(@live), do: drop(id)
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:refused, id, reason}, state) do
    if live({:refused, id}) != reason do
      :ets.insert(@live, {{:refused, id}, reason})
      Loopyard.broadcast(@topic, {:machines, :changed})
    end

    {:noreply, state}
  end

  def handle_cast({:switching, id, build, kept}, state) do
    :ets.insert(@live, {{:switching, id}, {build, System.monotonic_time(:millisecond), kept}})
    Loopyard.broadcast(@topic, {:machines, :changed})
    {:noreply, state}
  end

  def handle_cast({:turned_away, id, wire}, state) do
    if live({:turned_away, id}) != wire do
      :ets.insert(@live, {{:turned_away, id}, wire})
      Loopyard.broadcast(@topic, {:machines, :changed})
    end

    {:noreply, state}
  end

  def handle_cast({:learned, id, fun}, state) do
    with %{facts: facts} = attached <- live(id) do
      :ets.insert(@live, {id, %{attached | facts: fun.(facts)}})
      Loopyard.broadcast(@topic, {:machines, :changed})
    end

    {:noreply, state}
  end

  def handle_cast({:vitals, id, report}, state) do
    with %{} = attached <- live(id) do
      :ets.insert(@live, {id, %{attached | vitals: report}})
      Loopyard.broadcast(@topic, {:machines, :vitals})
    end

    {:noreply, state}
  end

  # Remote access changed: every runner elsewhere hears where the relay
  # is now, or that there is none.
  @impl true
  def handle_info(:remote, state) do
    case Loopyard.Remote.address() do
      same when same == state.relay ->
        {:noreply, state}

      relay ->
        for {id, %{pid: pid, via: via}} <- :ets.tab2list(@live),
            is_binary(id),
            via != :local,
            do: send(pid, {:send, {:relay_at, relay}})

        {:noreply, %{state | relay: relay}}
    end
  end

  # The addresses the machine link can be reached at, looked at now and
  # then (a new lease, a cable, Wi-Fi, a second card): when they change,
  # every runner elsewhere hears them, so one that cannot reach the address
  # it knows finds the new one, through the relay if need be.
  def handle_info({:addresses, why}, state) do
    if why == :again, do: Process.send_after(self(), {:addresses, :again}, @addresses_ms)

    case Loopyard.RunnerLink.addresses() do
      same when same == state.links ->
        {:noreply, state}

      links ->
        if links != [],
          do:
            for(
              {id, %{pid: pid, via: via}} <- :ets.tab2list(@live),
              is_binary(id),
              via != :local,
              do: send(pid, {:send, {:link_at, links}})
            )

        {:noreply, %{state | links: links}}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case :ets.match_object(@live, {:_, %{ref: ref}}) do
      [{id, was}] ->
        :ets.delete(@live, id)
        said(id, "its link is gone (it was #{was.via})")
        Loopyard.broadcast(@topic, {:machines, :changed})
        Loopyard.Agents.machine_detached(id)

      _ ->
        :ok
    end

    {:noreply, state}
  end

  # A line in the log for each time a machine's link comes and goes: what
  # happened to a machine while nobody looked is read there.
  defp said(id, what) do
    name = with %{name: name} when is_binary(name) <- get(id), do: name, else: (_ -> id)
    Logger.info("machines: #{name}: #{what}")
  end

  defp attach_now(id, pid, facts, procs, via, state) do
    said(id, "linked (#{via})")
    facts = Loopyard.LocalRunner.with_bridge(id, facts, Loopyard.CLI.exe())

    # This machine starts at login as this server does, not as the runner
    # it started: the server says it, from launchd.
    facts =
      if id == @local,
        do:
          Map.put(
            facts,
            "login",
            LoopyardRunner.Login.report(
              server_login(),
              Application.get_env(:loopyard, :login_spec)
            )
          ),
        else: facts

    # A second runner for the same machine replaces the first.
    with %{pid: old} when old != pid <- live(id), do: send(old, :close)

    :ets.insert(
      @live,
      {id, %{pid: pid, ref: Process.monitor(pid), facts: facts, vitals: nil, via: via}}
    )

    remember(id, facts)
    :ets.delete(@live, {:turned_away, id})
    :ets.delete(@live, {:refused, id})
    :ets.delete(@live, {:switching, id})
    # A runner elsewhere is told where it finds this server through the
    # relay, to fall back to when it cannot reach it directly.
    if via != :local, do: send(pid, {:send, {:relay_at, state.relay}})
    # And every address it reaches it at directly, to try in turn when the
    # one it knows does not answer (`LoopyardRunner.LinkAt`).
    if via != :local and state.links != [],
      do: send(pid, {:send, {:link_at, state.links}})

    # Whether to keep the machine awake, as an owner last set it.
    with %Machine{awake: on} <- get(id),
         true <- awake_offered?(facts),
         do: send(pid, {:send, {:set_awake, on}})

    offer_on_attach(id, pid, facts, via)
    Loopyard.broadcast(@topic, {:machines, :changed})
    Loopyard.Agents.machine_attached(id, procs)
    # The versions of each coding agent every machine runs.
    Loopyard.Harnesses.attached(id)
  end

  # What the runner said that matters while it is away: its folders and home.
  # A runner that does not say its roots leaves them unknown (nil), even if an
  # earlier one said them, since it does not hold to them.
  defp remember(id, facts) do
    roots =
      case facts["roots"] do
        [_ | _] = roots -> if Enum.all?(roots, &absolute?/1), do: roots
        _ -> nil
      end

    home = if is_binary(facts["home"]) and facts["home"] != "", do: facts["home"]

    with %Machine{roots: was, home: had} = machine when was != roots or had != home <- get(id) do
      Store.put(%{machine | roots: roots, home: home})
    end
  end

  defp absolute?(path), do: is_binary(path) and Path.type(path) == :absolute

  defp still_there(%MachineRequest{machine_id: nil}, _meant), do: :ok
  defp still_there(_request, %Machine{}), do: :ok

  defp still_there(_request, nil),
    do: {:error, "The machine it was to take the place of was removed."}

  defp gone,
    do: "That machine is no longer asking. Open Add a machine for a new command and run it there."

  defp answered(id) do
    Loopyard.broadcast(@topic, {:machines, {:answered, id}})
    Loopyard.broadcast(@topic, {:machines, :changed})
  end

  defp new_request(code, name, pin, info) do
    known = by_key(pin)

    with {:ok, meant} <- invitation(code) do
      cond do
        # Already one of these machines, by its key: the line run twice on
        # it. The key is trusted already, so there is nothing to allow.
        known != nil and (meant == nil or meant.id == known.id) ->
          with {:ok, _} <- Loopyard.Links.redeem(code), do: {:ok, known}

        length(requests()) >= @most_asking ->
          {:error,
           "Too many machines are asking to join at once. Allow or turn some away " <>
             "on the Machines page, then run the line again."}

        true ->
          with {:ok, %{"kind" => "machine"}} <- Loopyard.Links.redeem(code) do
            now = Loopyard.now()

            request =
              Store.put(%MachineRequest{
                id: Loopyard.new_id(),
                code_hash: code_hash(code),
                key: pin,
                name: name,
                model: text(info[:model]),
                system: text(info[:system]),
                via: if(info[:via] == :relayed, do: "relayed", else: "direct"),
                from: if(info[:via] == :relayed, do: nil, else: text(info[:from])),
                machine_id: meant && meant.id,
                created_at: now,
                expires_at: now + @ask_ms
              })

            Loopyard.broadcast(@topic, {:machines, {:asking, code, request.id}})
            Loopyard.broadcast(@topic, {:machines, :changed})
            {:ok, request}
          end
      end
    end
    |> case do
      {:ok, _} = ok -> ok
      {:error, text} when is_binary(text) -> {:error, text}
      _ -> {:error, "That command does not work: it works once, for an hour."}
    end
  end

  # What a runner says about its machine, kept short and only as text.
  defp text(value) when is_binary(value) do
    case value |> String.trim() |> String.slice(0, 80) do
      "" -> nil
      text -> if String.valid?(text), do: text
    end
  end

  defp text(_), do: nil

  # Requests long over are forgotten.
  defp sweep_requests do
    old = Loopyard.now() - @kept_ms

    for %MachineRequest{expires_at: at, id: id} <- Store.all(MachineRequest),
        at < old,
        do: Store.delete(MachineRequest, id)
  end

  # A key given a place: the machine it already is, the machine a line to
  # set one up again was for, or a new one.
  defp seat(meant, name, pin) do
    known = by_key(pin)

    machine =
      cond do
        # The same machine again: its key, its place.
        known != nil and (meant == nil or meant.id == known.id) ->
          known

        # Given to a machine already here: the key is that machine's now.
        # The runner that held its old key is let go, and so is one linked
        # with this key as another machine, which no longer is that one.
        meant != nil ->
          if known do
            Store.put(%{known | key: nil})
            drop(known.id)
          end

          drop(meant.id)
          machine = Store.put(%{get(meant.id) | key: pin})
          # Their kernels' links too, now that the old keys are no one's.
          if known, do: Loopyard.Kernels.close(known.id)
          Loopyard.Kernels.close(meant.id)
          machine

        true ->
          Store.put(%Machine{
            id: Loopyard.new_id(),
            name: name,
            key: pin,
            created_at: Loopyard.now()
          })
      end

    Loopyard.broadcast(@topic, {:machines, :changed})
    machine
  end

  # A machine's runner let go now, not when its link's end is noticed:
  # the row goes with its monitor, so its agents are told here (the
  # `:DOWN` that would have told them no longer finds it).
  defp drop(id) do
    case live(id) do
      %{pid: pid, ref: ref} ->
        Process.demonitor(ref, [:flush])
        send(pid, :close)
        :ets.delete(@live, id)
        Loopyard.broadcast(@topic, {:machines, :changed})
        Loopyard.Agents.machine_detached(id)

      nil ->
        :ok
    end

    :ets.delete(@live, {:turned_away, id})
    :ets.delete(@live, {:refused, id})
    :ets.delete(@live, {:switching, id})
  end
end
