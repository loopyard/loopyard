defmodule LoopyardWeb.InstallController do
  @moduledoc """
  Putting Loopyard on another machine with one line: a script that works out
  what the machine is, fetches the matching program from this mothership and
  starts its runner, which dials back here.

  Neither holds a secret, so both are served to anyone, signed in or not: the script
  is the same for everyone and the program is the public one. The join token
  is not in either; the runner asks for it on the machine.

  Fetched over this server's own TLS, the script carries the server's key
  (`Loopyard.ServerKey.pin/0`): it fetches the program pinned to that key and
  starts the runner with it, so from the first byte the new machine talks
  only to this server. The join command on the Machines page fetches the
  script pinned the same way.
  """
  use LoopyardWeb, :controller

  @builds ~w(loopyard-macos-arm64 loopyard-macos-x86_64 loopyard-linux-arm64 loopyard-linux-x86_64)

  def script(conn, _params) do
    conn
    |> put_resp_content_type("text/x-shellscript")
    |> send_resp(200, script_for(origin(conn), pin(conn)))
  end

  @doc """
  A runner trading the one-time code in its join line for its machine's
  token (`Loopyard.Machines.redeem_join/1`). The code is the proof; it works
  once.
  """
  def join(conn, %{"code" => code}) when is_binary(code) do
    case Loopyard.Machines.redeem_join(code) do
      {:ok, token} ->
        conn |> put_resp_content_type("text/plain") |> send_resp(200, token)

      :error ->
        send_resp(conn, 404, "That join code does not work: it works once, for ten minutes.\n")
    end
  end

  def join(conn, _params), do: send_resp(conn, 400, "Give the join code.\n")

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
  def build(file) do
    kept = Loopyard.path(["downloads", file])
    own = System.get_env("LOOPYARD_EXE")

    cond do
      File.regular?(kept) -> kept
      file == own_build() and is_binary(own) and File.regular?(own) -> own
      true -> nil
    end
  end

  @doc "The builds this mothership can hand out."
  def builds, do: Enum.filter(@builds, &build/1)

  # What this machine itself runs: the program it was started from serves
  # machines of its own kind with nothing set up.
  defp own_build do
    os =
      case :os.type() do
        {:unix, :darwin} -> "macos"
        _ -> "linux"
      end

    arch = :erlang.system_info(:system_architecture) |> to_string()
    arch = if arch =~ ~r/^(aarch64|arm)/, do: "arm64", else: "x86_64"
    "loopyard-#{os}-#{arch}"
  end

  defp origin(conn) do
    port = if conn.port in [80, 443], do: "", else: ":#{conn.port}"
    "#{conn.scheme}://#{conn.host}#{port}"
  end

  # The key, when the script was fetched over this server's own TLS. Behind a
  # proxy with a certificate from a public authority there is nothing to pin.
  # Every TLS listener of this server (the network one, and the one a
  # relay's visitors are handed to) answers with the server's own key.
  defp pin(%Plug.Conn{scheme: :https}), do: Loopyard.ServerKey.pin()

  defp pin(_conn), do: nil

  @doc "The curl flags that hold a fetch to `pin`: the key, not a signature, is checked."
  def curl_pin(nil), do: ""
  def curl_pin(pin), do: "--pinnedpubkey #{pin} -k "

  defp script_for(origin, pin) do
    """
    #!/bin/sh
    # Installs Loopyard on this machine and starts its runner, which joins the
    # Loopyard at #{origin}. Run as: curl -fsSL #{curl_pin(pin)}#{origin}/install.sh | sh -s -- NAME CODE [FOLDER]
    # CODE is the one-time code in the line the Machines page gives. FOLDER is
    # where agents may be started on this machine (default: your home folder).
    set -eu
    url="#{origin}"
    name="${1:-$(hostname -s 2>/dev/null || hostname)}"
    code="${2:-}"
    folder="${3:-$HOME}"

    case "$(uname -s)" in
      Darwin) os=macos ;;
      Linux) os=linux ;;
      *) echo "Loopyard runs on macOS and Linux; this is $(uname -s)." >&2; exit 1 ;;
    esac
    case "$(uname -m)" in
      arm64|aarch64) arch=arm64 ;;
      x86_64|amd64) arch=x86_64 ;;
      *) echo "Loopyard has no build for $(uname -m)." >&2; exit 1 ;;
    esac

    dir="${LOOPYARD_BIN:-$HOME/.local/bin}"
    mkdir -p "$dir"
    echo "Fetching Loopyard for $os $arch from $url"
    if ! curl -fsSL #{curl_pin(pin)}"$url/download/loopyard-$os-$arch" -o "$dir/loopyard.new"; then
      rm -f "$dir/loopyard.new"
      echo "That Loopyard has no build for $os $arch yet." >&2
      echo "Put one in its downloads folder as loopyard-$os-$arch and run this again." >&2
      exit 1
    fi
    chmod +x "$dir/loopyard.new"
    mv "$dir/loopyard.new" "$dir/loopyard"
    echo "Installed $dir/loopyard"

    if ! command -v claude >/dev/null 2>&1; then
      echo "Claude Code is not installed here yet. Agents on this machine need it:"
      echo "  curl -fsSL https://claude.ai/install.sh | bash"
    fi

    if [ -n "$code" ]; then
      if [ "$os" = macos ]; then
        echo "Joining as \\"$name\\" and keeping the runner going on this Mac."
        exec "$dir/loopyard" runner install --url "$url" #{if pin, do: "--key #{pin} ", else: ""}--name "$name" --path "$folder" --join "$code"
      fi
      echo "Joining as \\"$name\\". The runner runs until this ends; start it again with the same line without the code."
      exec "$dir/loopyard" runner start --url "$url" #{if pin, do: "--key #{pin} ", else: ""}--name "$name" --path "$folder" --join "$code"
    fi

    echo "Starting the runner as \\"$name\\". It asks for the join token."
    # The script came in on standard input; the token is typed at the terminal.
    exec "$dir/loopyard" runner start --url "$url" #{if pin, do: "--key #{pin} ", else: ""}--name "$name" --path "$folder" </dev/tty
    """
  end
end
