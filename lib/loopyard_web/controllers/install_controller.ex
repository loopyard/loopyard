defmodule LoopyardWeb.InstallController do
  @moduledoc """
  Adding a machine with one line, and the program it fetches.

  The Add a machine page gives one line to run on the new machine
  (`line/2`):

      curl -sSLk --pinnedpubkey 'sha256//…' https://ADDRESS:4040/machines/join/CODE | bash

  `GET /machines/join/:code` is the script for that code: it works out what
  the machine is, fetches the matching program from here, installs it, and
  starts the runner, asking with the code. The code works once, for an hour
  (`Loopyard.Machines.invite/2`); fetching the script does not spend it, so
  a preview of the link costs nothing. The runner spends it asking to join:
  `POST /machines/join/:code` with the machine's name, its model and macOS,
  and the certificate of the key it made for itself
  (`Loopyard.Machines.ask/4`). The machine is in only once an owner allows
  it; until then the runner asks after its request at
  `POST /machines/join/:code/wait` with its key's pin, which the server
  holds for up to ten seconds (`Loopyard.Machines.await/3`). Once the
  request is made the script is gone too: the runner it started keeps
  asking by itself, through a restart as well.

  Every answer is plain text, one word on the first line (`asking`,
  `allowed`, `refused`, `expired`), then what goes with it. Every refusal,
  including a script for a code that no longer works, is a script that says
  why and stops: the line has no `-f`, so curl hands it to the shell rather
  than printing only a status.

  The line works from wherever its address reaches: the server's own
  network, or the relay when it was opened through it. The script gives the
  runner both ways it may link (`--link`, the machine link on the server's
  network, and `--relay`, its address at the relay, when remote access is
  on), and the runner prefers the first (`LoopyardRunner.Link`).

  Neither carries a secret. The script holds the code, the server's
  addresses and its key; the program is the public one. Every fetch, the
  line's own included, is held to the server's key with curl's
  `--pinnedpubkey` (`-k` only because nobody signed the certificate; the
  key is still checked), so from the first byte the new machine talks only
  to this server, and only this server's words reach the shell.
  """
  use LoopyardWeb, :controller

  alias Loopyard.Machines

  @builds Loopyard.Builds.programs()

  @doc """
  The line to run on a machine to join it with `code`, fetched from
  `origin` (an https address of this server). Single-quoted, so a shell
  takes the key as it is.
  """
  def line(origin, code, without \\ []) do
    "curl -sSLk --pinnedpubkey #{quote_sh(Loopyard.ServerKey.pin())} #{origin}/machines/join/#{code} | bash" <>
      without_flags(without)
  end

  # The other command: a Mac set up without a terminal, screen sharing or
  # staying awake (`--no-shell`, `--no-screen`, `--no-awake`,
  # `LoopyardRunner.Abilities`). The script passes on these flags and
  # nothing else.
  defp without_flags(without) do
    case for(name <- ["shell", "screen", "awake"], name in without, do: " --no-" <> name) do
      [] -> ""
      flags -> " -s --" <> Enum.join(flags)
    end
  end

  def script(conn, %{"code" => code}) do
    case Machines.invitation(code) do
      {:ok, _machine} ->
        Loopyard.broadcast("machines", {:machines, {:fetched, code}})

        conn
        |> put_resp_content_type("text/x-shellscript")
        |> send_resp(200, script_for(conn, code))

      :error ->
        conn
        |> put_resp_content_type("text/x-shellscript")
        |> send_resp(
          404,
          refusal(
            "That command does not work any more: it works once, for an hour. " <>
              "Open #{name()}'s Add a machine page for a new one and run that."
          )
        )
    end
  end

  @doc """
  A runner asking to join with the code in its line: its machine's name,
  model and macOS, and the certificate (base64 DER) of its own key. The
  code is what lets it ask; an owner's Allow is what lets it in.
  """
  def join(conn, %{"code" => code, "name" => name, "certificate" => certificate} = params)
      when is_binary(name) and is_binary(certificate) do
    info = %{
      model: params["model"],
      system: params["system"],
      via: if(Loopyard.Remote.relayed?(conn.host), do: :relayed, else: :direct),
      from: conn.remote_ip |> :inet.ntoa() |> to_string()
    }

    with {:ok, der} <- Base.decode64(certificate),
         {:ok, answer} <- Machines.ask(code, name, der, info) do
      say(conn, answer)
    else
      {:error, text} -> send_resp(conn, 404, text <> "\n")
      :error -> send_resp(conn, 400, "That is not a certificate.\n")
    end
  end

  def join(conn, _params), do: send_resp(conn, 400, "Give the machine's name and certificate.\n")

  # How long a runner's question is held while nobody has answered: under
  # the runner's own fifteen seconds for an answer.
  @hold_ms Application.compile_env(:loopyard, :machine_hold_ms, 10_000)

  @doc """
  A runner that asked, asking what became of it: by the code it asked with
  and its key's pin. Held up to ten seconds while nobody has answered.
  """
  def wait(conn, %{"code" => code, "key" => pin}) when is_binary(pin) do
    case Machines.await(code, pin, @hold_ms) do
      :unknown -> send_resp(conn, 404, "#{name()} has no request from this Mac.\n")
      answer -> say(conn, answer)
    end
  end

  def wait(conn, _params), do: send_resp(conn, 400, "Give the key the machine asked with.\n")

  defp say(conn, answer) do
    text =
      case answer do
        %Loopyard.MachineRequest{} = request -> ["asking", name(), request.expires_at]
        {:asking, request} -> ["asking", name(), request.expires_at]
        %Loopyard.Machine{name: called} -> ["allowed", called, name()]
        {:allowed, %Loopyard.Machine{name: called}} -> ["allowed", called, name()]
        :refused -> ["refused", name()]
        :expired -> ["expired", name()]
      end

    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(200, Enum.join(text, "\n") <> "\n")
  end

  # What this Loopyard is called, as its pages say it.
  defp name, do: Loopyard.name()

  def download(conn, %{"file" => file}) do
    case file in @builds && build(file) do
      path when is_binary(path) ->
        conn
        |> put_resp_content_type("application/octet-stream")
        |> send_file(200, path)

      _ ->
        send_resp(conn, 404, "This Loopyard has no build called #{inspect(file)}.\n")
    end
  end

  @doc "The file for a build this mothership can hand out, or nil."
  def build(file), do: Loopyard.Builds.file(file)

  @doc "The builds this mothership can hand out."
  def builds, do: Enum.filter(@builds, &build/1)

  # The script for `code`, as this request reached the server. A machine
  # joins where the line was fetched from: that address reaches this server
  # from there. It links directly at that host when the line came that way,
  # or at the server's first network address when it came through the
  # relay; and through the relay when remote access is on.
  defp script_for(conn, code) do
    relay = Loopyard.Remote.address()
    relayed = Loopyard.Remote.relayed?(conn.host)

    link =
      with port when is_integer(port) <- Loopyard.RunnerLink.link_port(),
           host when is_binary(host) <- if(relayed, do: network_host(), else: host(conn)),
           do: "#{host}:#{port}"

    cond do
      conn.scheme != :https ->
        refusal(
          "Run the command from the server's Add a machine page as it gives it: an https " <>
            "address held to the server's key."
        )

      link == nil and relay == nil ->
        refusal(
          "This Loopyard is not listening for machines: its machine link's port was taken " <>
            "when it started, and remote access is off. Its log says which."
        )

      true ->
        joining(if(relayed, do: https(relay), else: origin(conn)), link, relay, code)
    end
  end

  # The server's first address on its own network, as a browser there would use it.
  defp network_host do
    case Loopyard.Connect.browser_addresses() do
      [{origin, _kind} | _] -> origin |> URI.parse() |> Map.fetch!(:host) |> bracket()
      [] -> nil
    end
  end

  defp refusal(text) do
    """
    #!/bin/sh
    echo #{quote_sh(text)} >&2
    exit 1
    """
  end

  defp joining(origin, link, relay, code) do
    ways =
      Enum.map_join([{"--link", link}, {"--relay", relay}], fn
        {_flag, nil} -> ""
        {flag, address} -> " #{flag} #{quote_sh(address)}"
      end)

    # All of it in a function called on the last line: a download cut
    # short ends inside the function, which is then never called.
    """
    #!/bin/sh
    # Joins this machine to a Loopyard, to run its agents. Every fetch is
    # held to that Loopyard's key, so this talks to nothing else.
    set -eu

    join_machine() {
      # What this Mac is set up without, from the Add a machine page's
      # other command: only these flags are passed on.
      without=""
      for flag in "$@"; do
        case "$flag" in
          --no-shell|--no-screen|--no-awake) without="$without $flag" ;;
          *) echo "This command takes --no-shell, --no-screen and --no-awake, not $flag." >&2; exit 1 ;;
        esac
      done
      url=#{quote_sh(origin)}
      key=#{quote_sh(Loopyard.ServerKey.pin())}
      code=#{quote_sh(code)}

      case "$(uname -s)" in
        Darwin) os=macos ;;
        Linux) echo "Joining a Linux machine with this line is not built yet; only Macs join this way." >&2; exit 1 ;;
        *) echo "Loopyard runs agents on Macs; this is $(uname -s)." >&2; exit 1 ;;
      esac
      case "$(uname -m)" in
        arm64|aarch64) arch=arm64 ;;
        x86_64|amd64) arch=x86_64 ;;
        *) echo "Loopyard has no build for $(uname -m)." >&2; exit 1 ;;
      esac

      # What the server calls this machine. It can be renamed there.
      name="$(scutil --get ComputerName 2>/dev/null || hostname)"

      dir="$HOME/.local/bin"
      mkdir -p "$dir"
      echo "Downloading Loopyard for this Mac from $url"
      if ! curl -fLk --progress-bar --pinnedpubkey "$key" "$url/download/loopyard-$os-$arch" -o "$dir/loopyard.new"; then
        rm -f "$dir/loopyard.new"
        echo "That Loopyard has no build for $os $arch." >&2
        exit 1
      fi
      chmod +x "$dir/loopyard.new"
      mv "$dir/loopyard.new" "$dir/loopyard"
      echo "Installed $dir/loopyard"

      echo

      # LOOPYARD_RUNNER_FOREGROUND=1 runs the runner in this terminal instead of
      # keeping it going at every login: for trying a join without changing what
      # this Mac starts.
      if [ -n "${LOOPYARD_RUNNER_FOREGROUND:-}" ]; then
        exec "$dir/loopyard" runner start --url "$url" --key "$key"#{ways} --name="$name" --path "$HOME" --join="$code"$without </dev/null
      fi
      exec "$dir/loopyard" runner install --url "$url" --key "$key"#{ways} --name="$name" --path "$HOME" --join="$code"$without </dev/null
    }

    join_machine "$@"
    """
  end

  defp origin(conn), do: https("#{host(conn)}:#{conn.port}")

  # `host:port` as an https address, the port left out where it goes without saying.
  defp https(address), do: "https://" <> String.replace_suffix(address, ":443", "")

  defp host(conn), do: bracket(conn.host)

  defp bracket(host), do: if(String.contains?(host, ":"), do: "[#{host}]", else: host)

  # Single quotes, for sh and bash alike: nothing inside is read as shell.
  defp quote_sh(text), do: "'" <> String.replace(text, "'", ~S('\'')) <> "'"
end
