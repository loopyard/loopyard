defmodule Aural.Plug do
  @moduledoc """
  The page and the sound, wherever the host forwards them:
  `forward "/aural", Aural.Plug`.

  `GET /` is a page with a player and no script. `GET /stream.wav` is the
  sound, sent as it is made.

  The sound has no end, but Apple's player (Safari, and anything on an
  iPhone) will not play a file whose length it cannot learn, and asks for
  parts of it by byte (`Range`) before it plays any. So the stream is
  dressed as a WAV half an hour long and answers those questions as a file
  would; the page's player is told to loop, so at the end it starts again.

  Half an hour is measured, not chosen: that player works out whether the
  rest of a file will arrive before it is needed, and sound that arrives
  only as fast as it plays never will. Given a file of half an hour it
  plays at once and says it can keep up; of four hours it plays but says
  it cannot; of twelve it waits for ever. A plain endless stream it refuses
  outright. Chrome plays any of them.
  """
  @behaviour Plug
  import Plug.Conn

  alias Aural.{Channel, Synth}

  # Half an hour of samples and the 44 bytes before them.
  @total 44 + 30 * 60 * Synth.rate() * 2
  @tail 1_048_576

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "GET", path_info: []} = conn, _opts) do
    conn
    |> put_resp_content_type("text/html")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(200, page("/" <> Enum.join(conn.script_name ++ ["stream.wav"], "/")))
  end

  def call(%Plug.Conn{method: "GET", path_info: ["stream.wav"]} = conn, _opts) do
    conn =
      conn
      |> put_resp_content_type("audio/wav", nil)
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("accept-ranges", "bytes")

    case range(conn) do
      nil ->
        conn |> send_chunked(200) |> stream(0, @total)

      {from, to} when from < @total and from <= to ->
        to = min(to, @total - 1)
        conn = put_resp_header(conn, "content-range", "bytes #{from}-#{to}/#{@total}")

        # A player's first question is often for the first two bytes alone.
        cond do
          to < 44 -> send_resp(conn, 206, binary_part(header(), from, to - from + 1))
          # Safari reads the end of a file before it plays the start, to see
          # what follows the sound. Nothing does: silence, sent at once.
          @total - from <= @tail -> send_resp(conn, 206, :binary.copy(<<0>>, to - from + 1))
          true -> conn |> send_chunked(206) |> stream(from, to - from + 1)
        end

      _ ->
        conn |> put_resp_header("content-range", "bytes */#{@total}") |> send_resp(416, "")
    end
  end

  def call(conn, _opts), do: send_resp(conn, 404, "Not found")

  # `bytes=A-B` or `bytes=A-`, the only kinds a player sends.
  defp range(conn) do
    with [value] <- get_req_header(conn, "range"),
         [_, from, to] <- Regex.run(~r/\Abytes=(\d{1,12})-(\d{0,12})\z/, value) do
      {String.to_integer(from), if(to == "", do: @total - 1, else: String.to_integer(to))}
    else
      _ -> nil
    end
  end

  # `left` bytes of the file from byte `from`. Where in the file a player
  # asks from says nothing about which sound it gets: it is always the sound
  # being made now. Only whole samples are sent, so a start in the middle of
  # one is first brought to the next.
  defp stream(conn, from, left) do
    head = if from < 44, do: binary_part(header(), from, 44 - from), else: <<>>
    pad = if from > 44 and rem(from - 44, 2) == 1, do: <<0>>, else: <<>>

    with {:ok, conn, left} <- put(conn, head <> pad, left),
         {:ok, conn, left} <- put(conn, Channel.listen(), left) do
      play(conn, left)
    else
      {:done, conn} -> conn
    end
  end

  defp play(conn, left) do
    receive do
      {:aural, pcm} ->
        case put(conn, pcm, left) do
          {:ok, conn, left} -> play(conn, left)
          {:done, conn} -> conn
        end
    after
      10_000 -> conn
    end
  end

  # Send up to `left` bytes; `:done` when that was the last or nobody is there.
  defp put(conn, <<>>, left), do: {:ok, conn, left}

  defp put(conn, bytes, left) do
    bytes = binary_part(bytes, 0, min(byte_size(bytes), left))

    case chunk(conn, bytes) do
      {:ok, conn} when byte_size(bytes) < left -> {:ok, conn, left - byte_size(bytes)}
      {:ok, conn} -> {:done, conn}
      {:error, _gone} -> {:done, conn}
    end
  end

  @doc """
  The 44 bytes a WAV starts with: 16-bit mono at the synth's rate, half an
  hour long.
  """
  def header do
    rate = Synth.rate()

    <<"RIFF", @total - 8::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16, 1::little-16,
      rate::little-32, rate * 2::little-32, 2::little-16, 16::little-16, "data",
      @total - 44::little-32>>
  end

  defp page(stream) do
    """
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
    <meta name="color-scheme" content="light dark">
    <title>Aural</title>
    <style>
    body { margin: 0; min-height: 100svh; display: grid; place-items: center;
      font: 17px/1.5 system-ui, sans-serif; background: Canvas; color: CanvasText; }
    main { width: min(100% - 3rem, 26rem); }
    h1 { font-size: 22px; margin: 0 0 .25rem; }
    p { margin: 0 0 1.5rem; opacity: .7; }
    audio { display: block; width: 100%; }
    </style>
    </head>
    <body>
    <main>
    <h1>Aural</h1>
    <p>A slow sound to work to. The chord fills out as more agents are working, and everyone listening hears the same one. Leave this page open and it keeps playing.</p>
    <audio controls loop preload="none" src="#{stream}">
    <a href="#{stream}">Open the sound</a>
    </audio>
    </main>
    </body>
    </html>
    """
  end
end
