# Aural

A sound to work to: a slow pad in the manner of Loscil, six voices of a
minor chord each swelling in and out on its own cycle, made on the server
and sent to every listener as the same bytes. The chord fills out as the
host says more is going on. A plain `<audio>` element plays it, so there is no
JavaScript, and any player that can open an address can listen.

It hangs off the side of its host. The host adds four things and nothing
else knows Aural is there:

```elixir
# mix.exs
{:aural, path: "packages/aural"}

# config/config.exs: how busy things are, from 0.0 to 1.0, asked every 2 s
# while someone listens. Leave it out and the sound stays level.
config :aural, level: {MyApp, :busy, []}

# router.ex, behind whatever guards the host's own pages
forward "/aural", Aural.Plug
```

and a link to `/aural` wherever it wants one. `GET /aural` is a page with a
player; `GET /aural/stream.wav` is the sound.

Nothing runs while nobody listens. With a listener, one process makes a
quarter second of sound every quarter second (24 kHz, 16-bit, mono: 48 kB a
second for each listener) and hands the same bytes to all of them. A new
listener is given the last ten seconds first: Safari will not start on less.

Apple's player also will not play a file whose length it cannot learn, and
asks for parts of it by byte before it plays any. So the stream is dressed
as a WAV half an hour long and answers `Range` as a file would, and the
page's player loops: every half hour it starts again. Why half an hour is in
`Aural.Plug`.

There is no encoder: no ffmpeg, no native code. The price is size. On a
phone's data plan this is 170 MB an hour.

Aural 0.1 (in this repository's history, before Loopyard 2) had nine tracks
and an MP3 encoder through ffmpeg. This is one track and no encoder.
