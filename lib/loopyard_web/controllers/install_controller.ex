defmodule LoopyardWeb.InstallController do
  @moduledoc """
  Putting Loopyard on another machine with one line: a script that works out
  what the machine is, fetches the matching program from this mothership and
  starts its runner, which dials back here.

  Neither holds a secret, so both are served without the password: the script
  is the same for everyone and the program is the public one. The join token
  is not in either; the runner asks for it on the machine.
  """
  use LoopyardWeb, :controller

  @builds ~w(loopyard-macos-arm64 loopyard-macos-x86_64 loopyard-linux-arm64 loopyard-linux-x86_64)

  def script(conn, _params) do
    conn
    |> put_resp_content_type("text/x-shellscript")
    |> send_resp(200, script_for(origin(conn)))
  end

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

  defp script_for(origin) do
    """
    #!/bin/sh
    # Installs Loopyard on this machine and starts its runner, which joins the
    # Loopyard at #{origin}. Run as: curl -fsSL #{origin}/install.sh | sh -s -- NAME
    set -eu
    url="#{origin}"
    name="${1:-$(hostname -s 2>/dev/null || hostname)}"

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
    if ! curl -fsSL "$url/download/loopyard-$os-$arch" -o "$dir/loopyard.new"; then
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

    echo "Starting the runner as \\"$name\\". It asks for the join token shown on the Machines page."
    # The script came in on standard input; the token is typed at the terminal.
    exec "$dir/loopyard" runner start --url "$url" --name "$name" </dev/tty
    """
  end
end
