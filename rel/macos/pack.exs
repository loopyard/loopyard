defmodule LoopyardPack.MacOS do
  # The Mac's program: a release turned into one signed native file (`mix
  # package`, mix.exs). What is in it, and why it is native, is at the top of
  # loopyard.c; how it is signed is in docs/loopyard-v2.md (Signing).
  #
  # Every Mach-O file of the release is signed, inside out, with the hardened
  # runtime, each under an identifier that stays the same from build to build:
  # `ai.loopyard.machine` for the program and Loopyard.app, and
  # `ai.loopyard.machine.<file>` for the rest.
  #
  # LOOPYARD_SIGN_AS names the identity in the keychain, as codesign takes it
  # (`Developer ID Application: …`); without it the signature is ad hoc, which
  # is whole but says no name.
  @moduledoc false

  @identifier "ai.loopyard.machine"
  @here __DIR__
  @minimum "13.0"

  def identifier, do: @identifier

  @doc "Sign what is in `root` and put Loopyard.app there; the folders to pack."
  def prepare(root, version) do
    for file <- machos(root), do: sign(file, name(file), entitlements(file))

    app = Path.join(root, "Loopyard.app")
    File.rm_rf!(app)
    File.mkdir_p!(Path.join(app, "Contents/MacOS"))
    plist = plist(app |> Path.join("Contents/Info.plist"), version)
    compile(Path.join(app, "Contents/MacOS/Loopyard"), plist, [])
    sign(app, @identifier, "launcher.entitlements")
    ["Loopyard.app"]
  end

  @doc "The one file: `launcher` (the script), `payload` (the tar) and `build` in a signed program."
  def pack(file, launcher, payload, build, version) do
    dir = Path.join(Path.dirname(payload), "loopyard-macos")
    File.rm_rf!(dir)
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "build"), build)
    File.write!(Path.join(dir, "launcher"), launcher)

    sections = [
      {"__build", Path.join(dir, "build")},
      {"__launcher", Path.join(dir, "launcher")},
      {"__payload", payload}
    ]

    # Alone in its folder: with an Info.plist beside it codesign takes the
    # folder for a bundle and seals that too, and the file, moved, is broken.
    out = Path.join(dir, "out/Loopyard")
    File.mkdir_p!(Path.dirname(out))
    compile(out, plist(Path.join(dir, "Info.plist"), version), sections)
    sign(out, @identifier, "launcher.entitlements")
    File.rename!(out, file)
    File.rm_rf!(dir)
    tool!("codesign", ["--verify", "--deep", "--strict", file])
  end

  defp plist(path, version) do
    # Numbers alone, as macOS wants a version.
    number = version |> String.split("-") |> hd()

    text =
      Path.join(@here, "Info.plist")
      |> File.read!()
      |> String.replace("@IDENTIFIER@", @identifier)
      |> String.replace("@VERSION@", number)

    File.write!(path, text)
    path
  end

  defp compile(out, plist, sections) do
    carried =
      for {name, file} <- [{"__info_plist", plist} | sections],
          segment = if(name == "__info_plist", do: "__TEXT", else: "__LOOPYARD"),
          do: "-Wl,-sectcreate,#{segment},#{name},#{file}"

    tool!(
      System.get_env("CC") || "cc",
      ["-O2", "-Wall", "-Werror", "-mmacosx-version-min=" <> @minimum, "-o", out] ++
        [Path.join(@here, "loopyard.c") | carried]
    )
  end

  defp name(file), do: @identifier <> "." <> String.replace(Path.basename(file), "_", "-")

  # The runtime itself compiles as it runs and loads libraries; nothing else
  # needs to be let off anything.
  defp entitlements(file),
    do: if(Path.basename(file) =~ ~r/^beam/, do: "runtime.entitlements")

  defp sign(path, identifier, entitlements) do
    as = System.get_env("LOOPYARD_SIGN_AS") || "-"

    # Only a signature to be notarized needs Apple's time on it.
    time = if as =~ ~r/^Developer ID/, do: "--timestamp", else: "--timestamp=none"
    more = if entitlements, do: ["--entitlements", Path.join(@here, entitlements)], else: []
    args = ["--force", "--sign", as, "--identifier", identifier, "--options", "runtime", time]
    tool!("codesign", args ++ more ++ [path])
  end

  # Every Mach-O file under `root` (a 64-bit one, or one for several chips).
  def machos(root) do
    for path <- Path.wildcard(Path.join(root, "{erts-*,lib}/**/*")),
        match?({:ok, %File.Stat{type: :regular}}, File.lstat(path)),
        {:ok, io} = File.open(path, [:read, :binary, :raw]),
        head = :file.read(io, 4),
        File.close(io),
        head in [{:ok, <<0xCFFAEDFE::32>>}, {:ok, <<0xCAFEBABE::32>>}],
        do: path
  end

  defp tool!(name, args) do
    case System.cmd(name, args, stderr_to_stdout: true) do
      {_, 0} -> :ok
      {out, _} -> Mix.raise("Packing: #{name} failed: #{out}")
    end
  end
end
