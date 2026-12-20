# mix run scripts/pack.exs OUT_DIR
# Packs the demo runner in its three modes, and the REAL runner as the
# installed packed build has it (its beams, untouched), into OUT_DIR.
[out] = System.argv()
build = Path.join(out, "build")
alias LyKernel.Dev.Pack

for mode <- ~w(good crash silent), do: Pack.pack("demo-" <> mode, [Pack.demo(mode, build)], out)

# A second good build: same code, different bytes, to show a switch between two good bundles.
{app, dir} = Pack.demo("good", Path.join(build, "b2"))
File.write!(Path.join([dir, "ebin", "build.txt"]), "second build")
Pack.pack("demo-good-2", [{app, dir}], out)

release = System.get_env("RELEASE_LIB")

if release do
  apps =
    for name <- ~w(loopyard_runner mint mint_web_socket hpax castore) do
      [dir | _] = Path.wildcard(Path.join(release, name <> "-*")) |> Enum.sort(:desc)
      {String.to_atom(name), dir}
    end

  Pack.pack("real-runner", apps, out, start: [:loopyard_runner])

  Pack.pack("real-runner-unconsolidated", apps, out,
    start: [:loopyard_runner],
    consolidate: false
  )
end

# The good demo without consolidated protocols: the trap, shown.
Pack.pack("demo-good-noconsol", [Pack.demo("good", Path.join(build, "b3"))], out,
  consolidate: false
)

# A big one (16 MB of incompressible bytes in priv/), to time a transfer and cut it.
{app, dir} = Pack.demo("good", Path.join(build, "b4"))
File.mkdir_p!(Path.join(dir, "priv"))
File.write!(Path.join([dir, "priv", "blob"]), :crypto.strong_rand_bytes(16_000_000))
Pack.pack("demo-big", [{app, dir}], out)
